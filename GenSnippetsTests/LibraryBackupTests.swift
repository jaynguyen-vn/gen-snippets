import AppKit
import XCTest
@testable import GenSnippets

final class LibraryBackupTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!
    private var storage: LocalStorageService!
    private var files: RichContentService!
    private var url: URL { root.appendingPathComponent("backup.json") }
    private let category = Category(_id: "work", name: "Work", description: nil, userId: nil,
                                    isDeleted: false, createdAt: nil, updatedAt: nil)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "GenSnippetsTests." + root.lastPathComponent
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        files = RichContentService(directory: root.appendingPathComponent("RichContent", isDirectory: true))
        storage = LocalStorageService(defaults: defaults, directory: files.richContentDirectory)
    }

    override func tearDownWithError() throws {
        storage.forceSave()
        defaults.removePersistentDomain(forName: "GenSnippetsTests." + root.lastPathComponent)
        try FileManager.default.removeItem(at: root)
    }

    private func snippet(_ id: String = "s", items: [RichContentItem]? = nil) -> Snippet {
        Snippet(_id: id, command: ";" + id, content: "Hello", description: "Greeting",
                categoryId: "work", userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil,
                contentType: items?.first?.type, richContentItems: items)
    }

    private func attachment(_ contents: String) throws -> RichContentItem {
        let original = root.appendingPathComponent("sample.txt")
        try Data(contents.utf8).write(to: original)
        return try XCTUnwrap(files.createFileItem(from: original, for: "s"))
    }

    private func read(_ item: RichContentItem) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: item.data))
    }

    func testCategoryDeletionMovesSnippetsWithoutTouchingFilesEvenAfterRelaunch() throws {
        let file = try attachment("original")
        var expected = snippet(items: [file])
        storage.saveCategories([category])
        storage.saveSnippets([expected])
        XCTAssertTrue(storage.deleteCategory(category.id))
        storage.forceSave()
        expected.categoryId = nil
        let reopened = LocalStorageService(defaults: defaults, directory: files.richContentDirectory)
        XCTAssertEqual(reopened.loadSnippets(), [expected])
        XCTAssertTrue(reopened.loadCategories().isEmpty)
        XCTAssertEqual(try read(file), Data("original".utf8))
        XCTAssertFalse(reopened.deleteCategory(category.id))
    }

    func testSameNameFilesDoNotOverwriteASavedAttachment() throws {
        let original = try attachment("first")
        let picked = try attachment("second")
        XCTAssertEqual(original.fileName, picked.fileName)
        XCTAssertNotEqual(original.data, picked.data)
        XCTAssertEqual(try read(original), Data("first".utf8))
        XCTAssertEqual(try read(picked), Data("second".utf8))
    }

    func testRestoreAfterSourceFilesDisappearRecreatesFileAndInlineDocument() throws {
        let file = try attachment("document")
        let rich = NSAttributedString(string: "Hello 🐈")
        let bytes = try rich.data(from: NSRange(location: 0, length: rich.length),
                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        let inline = try XCTUnwrap(files.createInlineRichTextItem(rtfdData: bytes, snippetId: "s"))
        storage.saveCategories([category])
        storage.saveSnippets([snippet(items: [inline, file])])
        try storage.writeBackup(to: url)
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains(root.lastPathComponent))
        try FileManager.default.removeItem(at: files.richContentDirectory)
        let current = snippet("new")
        storage.saveSnippets([current])
        let preview = try storage.readBackup(from: url)
        XCTAssertEqual(storage.loadSnippets(), [current])
        try storage.restoreBackup(preview)
        let reopened = LocalStorageService(defaults: defaults, directory: files.richContentDirectory)
        let restored = try XCTUnwrap(reopened.loadSnippets().first)
        XCTAssertEqual(restored.id, "s")
        XCTAssertEqual(restored.categoryId, "work")
        XCTAssertEqual(restored.allRichContentItems.map(\.id), [inline.id, file.id])
        XCTAssertEqual(try read(XCTUnwrap(restored.allRichContentItems.first)), bytes)
        XCTAssertEqual(try read(XCTUnwrap(restored.allRichContentItems.last)), Data("document".utf8))
    }

    func testRestoreAcceptsLegacySingleFileWhenStillAvailable() throws {
        let file = try attachment("legacy")
        let old = Snippet(_id: "s", command: ";s", content: "File", description: nil, categoryId: nil,
                          userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil,
                          contentType: .file, richContentData: file.data, richContentMimeType: "text/plain")
        let data = LocalStorageService.ExportData(categories: [], snippets: [old], exportDate: Date(), version: "1.0")
        try storage.restoreBackup(data)
        let restored = try XCTUnwrap(storage.loadSnippets().first?.allRichContentItems.first)
        XCTAssertNotEqual(restored.data, file.data)
        XCTAssertEqual(try read(restored), Data("legacy".utf8))
    }

    func testPreviewValidatesAndFreezesLegacyFilesBeforeConfirmation() throws {
        let file = try attachment("reviewed")
        let data = LocalStorageService.ExportData(categories: [], snippets: [snippet("old_id", items: [file])],
                                                  exportDate: Date(), version: "1.0")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(data).write(to: url)
        let preview = try storage.readBackup(from: url)
        try FileManager.default.removeItem(atPath: file.data)
        XCTAssertThrowsError(try storage.readBackup(from: url))
        try storage.restoreBackup(preview)
        let restored = try XCTUnwrap(storage.loadSnippets().first)
        XCTAssertEqual(restored.id, "old_id")
        XCTAssertEqual(try read(XCTUnwrap(restored.allRichContentItems.first)), Data("reviewed".utf8))
    }

    func testInvalidAttachmentRollsBackAllNewFilesAndLeavesCurrentLibrary() throws {
        let current = snippet("current")
        storage.saveSnippets([current])
        let first = RichContentItem(type: .file, data: Data("valid".utf8).base64EncodedString(), mimeType: "text/plain")
        let broken = RichContentItem(type: .file, data: "/missing/document.pdf", mimeType: "application/pdf")
        let data = LocalStorageService.ExportData(categories: [category], snippets: [snippet(items: [first, broken])],
                                                  exportDate: Date(), version: "2.0")
        XCTAssertThrowsError(try storage.restoreBackup(data))
        XCTAssertEqual(storage.loadSnippets(), [current])
        XCTAssertTrue(storage.loadCategories().isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: files.richContentDirectory.path).isEmpty)
    }

    func testMissingSourceCannotOverwriteGoodBackup() throws {
        storage.saveSnippets([snippet(items: [try attachment("original")])])
        try storage.writeBackup(to: url)
        let good = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: files.richContentDirectory)
        XCTAssertThrowsError(try storage.writeBackup(to: url))
        XCTAssertEqual(try Data(contentsOf: url), good)
    }

    func testChangesAfterPreviewRequireAnotherConfirmation() throws {
        try storage.writeBackup(to: url)
        let preview = try storage.readBackup(from: url)
        storage.saveSnippets([snippet()])
        XCTAssertThrowsError(try storage.restoreBackup(preview))
        XCTAssertEqual(storage.loadSnippets(), [snippet()])
    }

    func testCleanupOnlyRemovesUnreferencedFilesFromPriorLaunches() throws {
        let live = try attachment("keep")
        let old = try attachment("old")
        let paths = Set([live.data])
        files.cleanupOrphanedContent(keeping: paths, before: .distantPast)
        XCTAssertEqual(try read(old), Data("old".utf8))
        files.cleanupOrphanedContent(keeping: paths, before: .distantFuture)
        XCTAssertEqual(try read(live), Data("keep".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.data))
    }

    func testInvalidLibrarySkipsOrphanSweepAndDoesNotOverwriteDefaults() throws {
        let damaged = Data("malformed".utf8)
        defaults.set(damaged, forKey: "localSnippets")
        let reopened = LocalStorageService(defaults: defaults, directory: files.richContentDirectory)
        XCTAssertFalse(reopened.isLibraryAvailable)
        XCTAssertNil(reopened.createSnippet(snippet()))
        reopened.saveSnippets([snippet()])
        XCTAssertTrue(reopened.loadSnippets().isEmpty)
        XCTAssertThrowsError(try reopened.writeBackup(to: url))
        reopened.forceSave()
        XCTAssertEqual(defaults.data(forKey: "localSnippets"), damaged)
    }
}
