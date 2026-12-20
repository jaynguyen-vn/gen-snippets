import AppKit
import XCTest
@testable import GenSnippets

final class PortableAttachmentsTests: XCTestCase {
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

  override func setUpWithError() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
  }

  private func storage(_ name: String) throws -> LocalStorageService {
    let suite = "PortableAttachmentsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
    let directory = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return LocalStorageService(defaults: defaults, directory: directory)
  }

  private func file(_ data: String, named name: String = "notes.txt") -> RichContentItem {
    RichContentItem(type: .file, data: data, mimeType: "text/plain", fileName: name)
  }

  private func snippet(
    _ command: String, id: String = UUID().uuidString, categoryId: String? = nil, items: [RichContentItem]
  ) -> Snippet {
    Snippet(
      _id: id, command: command, content: "Sample", description: nil, categoryId: categoryId,
      userId: nil, isDeleted: false, createdAt: "created", updatedAt: nil,
      contentType: items.first?.type, richContentItems: items
    )
  }

  func testShareRoundTripRestoresMixedItemsAfterTheSourceDirectoryIsRemoved() throws {
    let source = try storage("source")
    let sender = ShareService(storage: source)
    let folder = source.attachments.directory
    let category = Category(
      _id: "work", name: "Work", description: nil, userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil
    )
    source.saveCategories([category])
    let doc = NSAttributedString(string: "hello")
    let rtfd = try doc.data(
      from: NSRange(location: 0, length: doc.length),
      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
    )
    let contents = [rtfd, Data("first".utf8), Data("second".utf8)]
    let files = ["a.rtfd", "a_notes.txt", "b_notes.txt"].map { folder.appendingPathComponent($0) }
    for (bytes, url) in zip(contents, files) { try bytes.write(to: url) }
    let items = [
      RichContentItem(type: .plainText, data: "Hello {time}", mimeType: "text/plain"),
      RichContentItem(type: .url, data: "https://example.org/", mimeType: "text/uri-list"),
      RichContentItem(type: .inlineRichText, data: files[0].path, mimeType: "text/rtfd"),
      file(files[1].path), file(files[2].path)
    ]
    let original = snippet(";share", categoryId: category.id, items: items)
    source.saveSnippets([original])
    source.forceSave()
    let destination = root.appendingPathComponent("share.json")
    let share = try sender.exportCategory(category)
    try sender.writeToFile(share, to: destination)
    try FileManager.default.removeItem(at: folder)

    let target = try storage("receiver")
    let receiver = ShareService(storage: target)
    let parsed = try receiver.parseShareFile(from: destination)
    let result = try receiver.importWithResolutions(shareData: parsed, resolutions: [:], targetCategoryId: nil)
    XCTAssertEqual(result.snippetsImported, 1)
    let imported = try XCTUnwrap(target.loadSnippets().first)
    XCTAssertNotEqual(imported.id, original.id)
    XCTAssertEqual(imported.categoryId, target.loadCategories().first?.id)
    let restored = imported.allRichContentItems
    XCTAssertEqual(restored.map(\.id), items.map(\.id))
    XCTAssertEqual(restored.map(\.fileName), items.map(\.fileName))
    XCTAssertEqual(restored.map(\.mimeType), items.map(\.mimeType))
    XCTAssertEqual(restored.prefix(2), items.prefix(2))
    XCTAssertEqual(Set(restored.dropFirst(2).map(\.data)).count, 3)
    for (item, expected) in zip(restored.dropFirst(2), contents) {
      XCTAssertTrue(item.data.hasPrefix(target.attachments.directory.path + "/" + imported.id + "_"))
      XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: item.data)), expected)
    }
  }

  func testLegacySingleImageAndLocalFileReferenceGetFreshOwnedPaths() throws {
    let store = try storage("legacy")
    let service = ShareService(storage: store)
    let image = try XCTUnwrap(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 3,
      hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ))
    image.setColor(.red, atX: 0, y: 0)
    let jpeg = try XCTUnwrap(image.representation(using: .jpeg, properties: [:]))
    XCTAssertTrue(jpeg.base64EncodedString().hasPrefix("/"))
    let legacy = Snippet(
      _id: "legacy", command: ";pic", content: "Photo", description: nil, categoryId: nil,
      userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil, contentType: .image,
      richContentData: jpeg.base64EncodedString(), richContentMimeType: "image/jpeg"
    )
    store.saveSnippets([legacy])
    store.forceSave()
    let share = try service.exportSnippets([legacy.id])
    let result = try service.importWithResolutions(
      shareData: share, resolutions: [";pic": .rename(newCommand: ";pic2")], targetCategoryId: nil
    )
    XCTAssertEqual(result.snippetsRenamed, 1)
    let copy = try XCTUnwrap(store.loadSnippets().first { $0.command == ";pic2" })
    let restored = try XCTUnwrap(copy.allRichContentItems.first)
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restored.data)), jpeg)

    let original = store.attachments.directory.appendingPathComponent("old_notes.txt")
    let bytes = Data("legacy file".utf8)
    try bytes.write(to: original)
    let items = try store.attachments.decode([file(original.path)], snippetId: "new")
    let newPath = try XCTUnwrap(items.first?.data)
    XCTAssertNotEqual(newPath, original.path)
    XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: newPath)), bytes)
    XCTAssertEqual(try Data(contentsOf: original), bytes)
  }

  func testFailedShareOverwriteRollsBackFilesAndCategoryAndPreservesOriginal() throws {
    let store = try storage("rollback")
    let service = ShareService(storage: store)
    let directory = store.attachments.directory
    let original = directory.appendingPathComponent("existing_notes.txt")
    let bytes = Data("original".utf8)
    try bytes.write(to: original)
    let previous = snippet(";replace", id: "existing", items: [file(original.path)])
    store.saveSnippets([previous])
    store.forceSave()
    let valid = ShareSnippet(
      command: ";replace", content: "replace", richContentItems: [file(Data("new".utf8).base64EncodedString())]
    )
    let corrupt = ShareSnippet(command: ";bad", content: "bad", richContentItems: [file("invalid!base64")])
    let incoming = ShareExportData(categoryName: "New", snippets: [valid, corrupt])
    XCTAssertThrowsError(try service.importWithResolutions(
      shareData: incoming, resolutions: [";replace": .overwrite], targetCategoryId: nil
    ))
    XCTAssertEqual(store.loadSnippets(), [previous])
    XCTAssertTrue(store.loadCategories().isEmpty)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [original.lastPathComponent])
    XCTAssertEqual(try Data(contentsOf: original), bytes)
  }

  func testSkippedConflictIgnoresMissingAttachmentAndDoesNotCreateCategory() throws {
    let store = try storage("skip")
    let service = ShareService(storage: store)
    let previous = snippet(";skip", items: [])
    store.saveSnippets([previous])
    store.forceSave()
    let missing = store.attachments.directory.appendingPathComponent("missing.txt")
    let incoming = ShareSnippet(command: ";skip", content: "skip", richContentItems: [file(missing.path)])
    let result = try service.importWithResolutions(
      shareData: ShareExportData(categoryName: "New", snippets: [incoming]),
      resolutions: [";skip": .skip], targetCategoryId: nil
    )
    XCTAssertEqual(result.snippetsSkipped, 1)
    XCTAssertFalse(result.hasChanges)
    XCTAssertTrue(store.loadCategories().isEmpty)
    XCTAssertEqual(store.loadSnippets(), [previous])
  }

  func testRefusesMissingFilesTraversalAndSymlinksForBothImportAndExport() throws {
    let codec = try storage("safe").attachments
    let outside = root.appendingPathComponent("safe-neighbor.txt")
    try Data("private".utf8).write(to: outside)
    let link = codec.directory.appendingPathComponent("link.txt")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    for path in [outside.path, codec.directory.path + "/../safe-neighbor.txt", link.path,
                 codec.directory.path + "/missing.txt", "relative/path.txt"] {
      XCTAssertThrowsError(try codec.encode([file(path)]))
      XCTAssertThrowsError(try codec.decode([file(path)], snippetId: "owner"))
    }
    let payload = file(Data("test".utf8).base64EncodedString(), named: "../../escape.txt")
    XCTAssertThrowsError(try codec.decode([payload], snippetId: "../outside"))
    let restored = try XCTUnwrap(codec.decode([payload], snippetId: "owner").first)
    XCTAssertEqual(URL(fileURLWithPath: restored.data).deletingLastPathComponent().path, codec.directory.path)
  }

  func testShareRejectsDuplicateCommandsAndConflictingRenamesWithoutChangingLibrary() throws {
    let store = try storage("conflicts")
    let service = ShareService(storage: store)
    let original = snippet(";addr", items: [])
    store.saveSnippets([original])
    let first = ShareSnippet(command: ";other", content: "First")
    let second = ShareSnippet(command: ";addr", content: "Second")
    for incoming in [[first, first], [second, first]] {
      XCTAssertThrowsError(try service.importWithResolutions(
        shareData: ShareExportData(snippets: incoming),
        resolutions: [";addr": .rename(newCommand: ";other")], targetCategoryId: nil
      ))
      XCTAssertEqual(store.loadSnippets(), [original])
    }
    XCTAssertFalse(service.generateUniqueCommand(";addr").hasPrefix(";addr"))
  }

  func testInvalidDocumentOrImageDoesNotLeaveEarlierFilesBehind() throws {
    let codec = try storage("invalid").attachments
    let data = Data("invalid attachment".utf8).base64EncodedString()
    for type in [RichContentType.image, .inlineRichText] {
      let malformed = RichContentItem(type: type, data: data, mimeType: "application/octet-stream")
      XCTAssertThrowsError(try codec.encode([malformed]))
      XCTAssertThrowsError(try codec.decode([file(data), malformed], snippetId: "owner"))
      XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: codec.directory.path).isEmpty)
    }
  }
}
