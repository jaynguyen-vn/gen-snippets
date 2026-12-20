import AppKit
import Combine

/// Workspace notifications and UI actions update the policy on the main thread.
/// The per-keystroke check only reads the cached decision, without AppKit or UserDefaults.
final class ExpansionPreferences: ObservableObject {
  static let shared = ExpansionPreferences(
    defaults: .standard,
    ownBundleID: Bundle.main.bundleIdentifier,
    resetInputBuffer: { TextReplacementService.shared.resetInputBuffer() }
  )

  private enum Key {
    static let pausedUntil = "ExpansionPausedUntil"
    static let excludedApps = "ExpansionExcludedBundleIDs"
  }

  private let defaults: UserDefaults
  private let ownBundleID: String?
  private let resetInputBuffer: () -> Void
  private let lock = NSLock()
  private typealias Application = (bundleID: String, processID: pid_t)
  private var activeApplication: Application?
  private var allowedApplication: Application?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private var expirationTimer: Timer?

  /// A distant future date represents an explicit pause until the user resumes.
  @Published private(set) var pausedUntil: Date? = nil
  @Published private(set) var excludedBundleIDs: Set<String>

  var searchVisible = false {
    didSet {
      if oldValue != searchVisible { updateTypingPolicy() }
    }
  }

  var allowsTyping: Bool {
    lock.lock()
    defer { lock.unlock() }
    return allowedApplication != nil
  }

  /// The frontmost process can change before the workspace notification arrives.
  /// Check its identity after a trigger matches, before the engine deletes any text.
  func allowsTyping(in application: NSRunningApplication) -> Bool {
    let id = application.bundleIdentifier
    let pid = application.processIdentifier
    lock.lock()
    defer { lock.unlock() }
    guard let allowed = allowedApplication else { return false }
    return allowed.bundleID == id && allowed.processID == pid
  }

  init(defaults: UserDefaults, ownBundleID: String?, resetInputBuffer: @escaping () -> Void) {
    self.defaults = defaults
    self.ownBundleID = ownBundleID
    self.resetInputBuffer = resetInputBuffer
    excludedBundleIDs = Set(defaults.stringArray(forKey: Key.excludedApps) ?? [])
    if let deadline = defaults.object(forKey: Key.pausedUntil) as? Date {
      if deadline > Date() {
        pausedUntil = deadline
      } else {
        defaults.removeObject(forKey: Key.pausedUntil)
      }
    }
  }

  deinit {
    expirationTimer?.invalidate()
    for (center, observer) in observers { center.removeObserver(observer) }
  }

  func start() {
    guard observers.isEmpty else { return }
    let workspace = NSWorkspace.shared
    let center = workspace.notificationCenter
    let activation = center.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] notification in
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      self?.activate(app ?? workspace.frontmostApplication)
    }
    let wake = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
      [weak self] _ in
      self?.activate(workspace.frontmostApplication)
      self?.refreshPause()
    }
    let clock = NotificationCenter.default.addObserver(
      forName: .NSSystemClockDidChange, object: nil, queue: .main
    ) { [weak self] _ in
      self?.refreshPause()
    }
    observers = [(center, activation), (center, wake), (.default, clock)]
    activate(workspace.frontmostApplication)
    refreshPause()
  }

  private func activate(_ application: NSRunningApplication?) {
    activate(bundleID: application?.bundleIdentifier, processID: application?.processIdentifier ?? -1)
  }

  func activate(bundleID: String?, processID: pid_t) {
    activeApplication = bundleID.map { ($0, processID) }
    // A different process can have the same bundle ID, or simply also be allowed.
    updateTypingPolicy()
  }

  func pause(until deadline: Date = .distantFuture) {
    guard deadline > Date() else { return }
    pausedUntil = deadline
    updateTypingPolicy()
    defaults.set(deadline, forKey: Key.pausedUntil)
    refreshPause()
  }

  func resume() {
    expirationTimer?.invalidate()
    expirationTimer = nil
    pausedUntil = nil
    updateTypingPolicy()
    defaults.removeObject(forKey: Key.pausedUntil)
  }

  func refreshPause(at now: Date = Date()) {
    expirationTimer?.invalidate()
    expirationTimer = nil
    guard let deadline = pausedUntil, deadline != .distantFuture else { return }
    if deadline <= now {
      resume()
      return
    }
    guard !observers.isEmpty else { return }
    let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
      self?.refreshPause()
    }
    expirationTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func exclude(bundleID: String) {
    guard !bundleID.isEmpty, bundleID != ownBundleID, !excludedBundleIDs.contains(bundleID) else { return }
    excludedBundleIDs.insert(bundleID)
    saveExclusions()
  }

  func removeExclusion(bundleID: String) {
    guard excludedBundleIDs.contains(bundleID) else { return }
    excludedBundleIDs.remove(bundleID)
    saveExclusions()
  }

  private func saveExclusions() {
    updateTypingPolicy()
    defaults.set(excludedBundleIDs.sorted(), forKey: Key.excludedApps)
  }

  private func updateTypingPolicy() {
    // Close the gate before clearing the old app's buffer. Never call the engine under this lock.
    lock.lock()
    allowedApplication = nil
    lock.unlock()
    resetInputBuffer()
    guard let app = activeApplication, app.bundleID != ownBundleID, !excludedBundleIDs.contains(app.bundleID),
          pausedUntil == nil, !searchVisible else { return }
    lock.lock()
    allowedApplication = app
    lock.unlock()
  }
}
