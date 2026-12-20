import XCTest
@testable import GenSnippets

final class AutomaticBackupTests: XCTestCase {
  private var defaults: UserDefaults!
  private var storage: LocalStorageService!
  private var history: BackupHistory!
  private var root: URL!
  private var attachments: URL!
  private var backups: URL!

  override func setUpWithError() throws {
    let name = "AutomaticBackupTests.\(UUID().uuidString)"
    let suite = try XCTUnwrap(UserDefaults(suiteName: name))
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
    root = directory
    defaults = suite
    attachments = root.appendingPathComponent("RichContent", isDirectory: true)
    backups = root.appendingPathComponent("Backups", isDirectory: true)
    try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
    let localStorage = LocalStorageService(defaults: suite, directory: attachments)
    storage = localStorage
    history = BackupHistory(directory: backups, storage: storage)
    addTeardownBlock {
      localStorage.forceSave()
      suite.removePersistentDomain(forName: name)
      try FileManager.default.removeItem(at: directory)
    }
  }

  private func snippet(_ command: String, withMissingFile: Bool = false) -> Snippet {
    let item = RichContentItem(
      type: .file, data: attachments.appendingPathComponent("missing.pdf").path,
      mimeType: "application/pdf", fileName: "missing.pdf"
    )
    return Snippet(
      _id: UUID().uuidString, command: command, content: "Text", description: nil,
      categoryId: nil, userId: nil, isDeleted: nil, createdAt: nil, updatedAt: nil,
      richContentItems: withMissingFile ? [item] : nil
    )
  }

  private func day(_ offset: Int) throws -> Date {
    let start = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_760_000_000))
    return try XCTUnwrap(Calendar.current.date(byAdding: .day, value: offset, to: start))
  }

  @MainActor
  func testOptOutPersistsAndDoesNotPreventManualExport() async throws {
    storage.saveSnippets([snippet("hello")])
    let service = AutomaticBackupService(history: history, defaults: defaults)
    XCTAssertTrue(service.isEnabled)
    service.setEnabled(false)
    let relaunched = AutomaticBackupService(history: history, defaults: defaults)
    XCTAssertFalse(relaunched.isEnabled)
    let result = await history.check(daily: relaunched.isEnabled)
    XCTAssertNil(result.error)
    XCTAssertTrue(result.versions.isEmpty)
    let export = root.appendingPathComponent("manual.json")
    try await history.export(to: export)
    XCTAssertEqual(try storage.readBackup(from: export).snippets.first?.command, "hello")
    XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path))
  }

  func testEmptyLaunchThenOverlappingChecksAndRelaunchProduceOneVersionPerLocalDay() async throws {
    let today = try day(0)
    let empty = await history.check(daily: true, now: today)
    XCTAssertNil(empty.error)
    XCTAssertTrue(empty.versions.isEmpty)

    storage.saveSnippets([snippet("first")])
    let active = try XCTUnwrap(history)
    async let first = active.check(daily: true, now: today)
    async let second = active.check(daily: true, now: today)
    let checks = await [first, second]
    let url = try XCTUnwrap(checks.first?.versions.first?.url)
    for status in checks {
      XCTAssertNil(status.error)
      XCTAssertEqual(status.versions.map(\.url), [url])
    }

    storage.saveSnippets([snippet("changed")])
    let reopened = BackupHistory(directory: backups, storage: storage)
    let later = await reopened.check(daily: true, now: today.addingTimeInterval(3600))
    XCTAssertEqual(later.versions.map(\.url), [url])
    XCTAssertEqual(try storage.readBackup(from: url).snippets.first?.command, "first")
    let tomorrow = await reopened.check(daily: true, now: try day(1))
    XCTAssertEqual(tomorrow.versions.count, 2)
    let latest = try XCTUnwrap(tomorrow.versions.first)
    XCTAssertEqual(try storage.readBackup(from: latest.url).snippets.first?.command, "changed")
  }

  func testRotationOnlyRemovesOldManagedFilesAfterSuccessfulWrite() async throws {
    var urls: [URL] = []
    for index in 0..<7 {
      storage.saveSnippets([snippet("day\(index)")])
      let result = await history.check(daily: true, now: try day(index))
      XCTAssertNil(result.error)
      urls.insert(try XCTUnwrap(result.versions.first?.url), at: 0)
    }
    let manual = backups.appendingPathComponent("GenSnippets-Daily-manual.json")
    try await history.export(to: manual)
    let link = BackupHistory.Version(in: backups, kind: .daily, date: try day(-1)).url
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: manual)

    storage.saveSnippets([snippet("broken", withMissingFile: true)])
    let failed = await history.check(daily: true, now: try day(7))
    XCTAssertNotNil(failed.error)
    XCTAssertEqual(failed.versions.map(\.url), urls)
    let path = attachments.appendingPathComponent("broken_image.png")
    try Data("damaged image".utf8).write(to: path)
    let corrupted = Snippet(
      _id: "broken", command: ";img", content: "photo", description: nil, categoryId: nil,
      userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil,
      richContentItems: [RichContentItem(type: .image, data: path.path, mimeType: "image/png")]
    )
    storage.saveSnippets([corrupted])
    let invalid = await history.check(daily: true, now: try day(7))
    XCTAssertNotNil(invalid.error)
    XCTAssertEqual(invalid.versions.map(\.url), urls)
    storage.saveSnippets([snippet("repaired")])
    let retry = await history.check(daily: true, now: try day(7))
    XCTAssertNil(retry.error)
    XCTAssertEqual(retry.versions.count, 7)
    XCTAssertEqual(Array(retry.versions.dropFirst().map(\.url)), Array(urls.dropLast()))
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(urls.last).path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
    XCTAssertEqual(try storage.readBackup(from: manual).snippets.first?.command, "day6")
  }

  func testPreviewIsReadOnlyAndRestoreKeepsAUsableCopyOfTheCurrentLibrary() async throws {
    let file = root.appendingPathComponent("backup.json")
    storage.saveSnippets([snippet("old")])
    try await history.export(to: file)
    storage.saveSnippets([snippet("current"), snippet("other")])
    let preview = try await history.preview(from: file)
    XCTAssertEqual(preview.currentSnippets, 2)
    XCTAssertEqual(preview.data.snippets.count, 1)
    XCTAssertEqual(storage.loadSnippets().map(\.command), ["current", "other"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: backups.path))

    // Replacing the file after preview must not change what was approved.
    try await history.export(to: file)
    let restored = try await history.restore(preview)
    XCTAssertEqual(storage.loadSnippets().map(\.command), ["old"])
    let copy = try XCTUnwrap(restored.versions.first)
    XCTAssertEqual(copy.kind, .beforeRestore)
    let undo = try await history.preview(from: copy.url)
    _ = try await history.restore(undo)
    XCTAssertEqual(storage.loadSnippets().map(\.command), ["current", "other"])
  }

  func testMissingCurrentAttachmentRequiresSeparateApprovalBeforeRecovery() async throws {
    let file = root.appendingPathComponent("valid.json")
    storage.saveSnippets([snippet("valid")])
    try await history.export(to: file)
    storage.saveSnippets([snippet("broken", withMissingFile: true)])
    let preview = try await history.preview(from: file)
    do {
      _ = try await history.restore(preview)
      XCTFail("A failed safety copy must interrupt the restore")
    } catch is BackupHistory.SafetyCopyFailure {
      XCTAssertEqual(storage.loadSnippets().map(\.command), ["broken"])
    }

    let recovered = try await history.restore(preview, withoutSafetyCopy: true)
    XCTAssertTrue(recovered.versions.isEmpty)
    XCTAssertEqual(storage.loadSnippets().map(\.command), ["valid"])
  }
}
