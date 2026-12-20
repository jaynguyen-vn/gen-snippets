import Combine
import Foundation

/// Keep all backup I/O, including a safety copy and the corresponding restore,
/// in one serial context off the main thread.
actor BackupHistory {
  struct Version: Identifiable {
    enum Kind: String {
      case daily = "Daily"
      case beforeRestore = "BeforeRestore"
    }

    let url: URL
    let date: Date
    let kind: Kind
    var id: URL { url }

    // Only files with our exact naming scheme participate in retention. Use UTC
    // for ordering, but decide whether a daily backup is due in local time.
    private static let timestamp: DateFormatter = {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.dateFormat = "yyyyMMdd'T'HHmmssSSS'Z'"
      return formatter
    }()

    init(in directory: URL, kind: Kind, date: Date) {
      let stamp = Self.timestamp.string(from: date)
      let name = "GenSnippets-\(kind.rawValue)-\(stamp)-\(UUID().uuidString).json"
      self.url = directory.appendingPathComponent(name)
      self.date = date
      self.kind = kind
    }

    init?(url: URL) {
      let parts = url.deletingPathExtension().lastPathComponent.split(
        separator: "-", maxSplits: 3, omittingEmptySubsequences: false
      )
      guard url.pathExtension == "json", parts.count == 4, parts[0] == "GenSnippets",
            let kind = Kind(rawValue: String(parts[1])),
            let date = Self.timestamp.date(from: String(parts[2])),
            Self.timestamp.string(from: date) == parts[2],
            UUID(uuidString: String(parts[3])) != nil else { return nil }
      self.url = url
      self.date = date
      self.kind = kind
    }
  }

  struct Status {
    var versions: [Version] = []
    var error: String?
  }

  struct Preview {
    let fileName: String
    let data: LocalStorageService.ExportData
    let currentCategories: Int
    let currentSnippets: Int
  }

  struct SafetyCopyFailure: LocalizedError {
    let cause: Error
    var errorDescription: String? { cause.localizedDescription }
  }

  static let limit = 7
  nonisolated let directory: URL
  private let storage: LocalStorageService

  init(directory: URL, storage: LocalStorageService) {
    self.directory = directory
    self.storage = storage
  }

  private var hasData: Bool {
    // A damaged library can look empty. Attempt the copy so the user sees a warning.
    !storage.isLibraryAvailable || !storage.loadCategories().isEmpty || !storage.loadSnippets().isEmpty
  }

  func check(daily: Bool, now: Date = Date()) -> Status {
    var status = Status()
    do {
      status.versions = try listVersions()
      let hasToday = status.versions.contains {
        $0.kind == .daily && Calendar.current.isDate($0.date, inSameDayAs: now)
      }
      if daily && !hasToday && hasData {
        let version = try save(.daily, at: now)
        status.versions.insert(version, at: 0)
      }

      // Do not prune on a failed write. Cleanup errors must not turn an
      // already completed restore into a reported restore failure.
      while status.versions.count > Self.limit, let oldest = status.versions.last {
        try FileManager.default.removeItem(at: oldest.url)
        status.versions.removeLast()
      }
    } catch {
      status.error = error.localizedDescription
    }
    return status
  }

  func export(to url: URL) throws {
    try storage.writeBackup(to: url)
  }

  func preview(from url: URL) throws -> Preview {
    Preview(
      fileName: url.lastPathComponent, data: try storage.readBackup(from: url),
      currentCategories: storage.loadCategories().count, currentSnippets: storage.loadSnippets().count
    )
  }

  func restore(_ preview: Preview, withoutSafetyCopy: Bool = false) throws -> Status {
    guard preview.data.previewRevision == storage.currentRevision else {
      throw LocalStorageService.BackupError.libraryChanged
    }
    if !withoutSafetyCopy && hasData {
      do {
        _ = try save(.beforeRestore, at: Date())
      } catch {
        throw SafetyCopyFailure(cause: error)
      }
    }
    // Restore the exact bytes already reviewed, even if the source file changed.
    try storage.restoreBackup(preview.data)
    return check(daily: false)
  }

  private func save(_ kind: Version.Kind, at date: Date) throws -> Version {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    let version = Version(in: directory, kind: kind, date: date)
    try storage.writeBackup(to: version.url)
    return version
  }

  private func listVersions() throws -> [Version] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
    let files: [URL]
    do {
      files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
    } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
      return []
    }
    return try files.compactMap { url -> Version? in
      // Directory enumeration may resolve /var to /private/var. Preserve the same
      // version identity as the original write, including after a refresh.
      guard let version = Version(url: directory.appendingPathComponent(url.lastPathComponent)) else { return nil }
      let values = try url.resourceValues(forKeys: keys)
      return values.isRegularFile == true && values.isSymbolicLink != true ? version : nil
    }.sorted { $0.date > $1.date }
  }
}

@MainActor
final class AutomaticBackupService: ObservableObject {
  static let shared = AutomaticBackupService(
    history: BackupHistory(
      directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GenSnippets/Backups", isDirectory: true),
      storage: .shared
    ),
    defaults: .standard
  )

  let history: BackupHistory
  @Published private(set) var status = BackupHistory.Status()
  @Published private(set) var isChecking = false
  @Published private(set) var isEnabled: Bool
  private static let enabledKey = "AutomaticBackupsEnabled"
  private let defaults: UserDefaults
  private var timer: AnyCancellable?
  private var firstSnippets: AnyCancellable?

  init(history: BackupHistory, defaults: UserDefaults) {
    self.history = history
    self.defaults = defaults
    isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
  }

  func start() {
    guard timer == nil else { return }
    // Recheck after sleep or an empty launch without depending on a window staying open.
    timer = Timer.publish(every: 3600, tolerance: 60, on: .main, in: .common)
      .autoconnect()
      .sink { [weak self] _ in
        guard let self = self, self.isEnabled else { return }
        self.refresh()
      }
    firstSnippets = NotificationCenter.default.publisher(for: Notification.Name("SnippetsUpdated"))
      .receive(on: DispatchQueue.main)
      .sink { [weak self] notification in
        guard let self = self, self.isEnabled, self.status.versions.isEmpty, self.status.error == nil,
              let snippets = notification.object as? [Snippet], !snippets.isEmpty else { return }
        self.refresh()
      }
    if isEnabled { refresh() }
  }

  func setEnabled(_ enabled: Bool) {
    isEnabled = enabled
    defaults.set(enabled, forKey: Self.enabledKey)
    if enabled { refresh() }
  }

  func refresh() {
    guard !isChecking else { return }
    isChecking = true
    Task {
      status = await history.check(daily: isEnabled)
      isChecking = false
    }
  }

  func restore(_ preview: BackupHistory.Preview, withoutSafetyCopy: Bool) async throws {
    status = try await history.restore(preview, withoutSafetyCopy: withoutSafetyCopy)
    NotificationCenter.default.post(
      name: Notification.Name("RefreshData"), object: nil, userInfo: ["fullRestore": true]
    )
  }
}
