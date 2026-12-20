import XCTest
@testable import GenSnippets

final class CommandValidationTests: XCTestCase {
  private func snippet(
    _ command: String, id: String = "one", content: String = "Text", items: [RichContentItem]? = nil
  ) -> Snippet {
    Snippet(
      _id: id, command: command, content: content, description: nil, categoryId: "work",
      userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil, richContentItems: items
    )
  }

  func testBoundsApplyToTrimmedCharactersForNewAndRenamedCommands() {
    let original = snippet(";old")
    let fifty = String(repeating: "e\u{301}", count: 50)
    for command in ["", "  ", " x ", fifty + "y"] {
      let result = CommandValidation(command, in: [])
      XCTAssertEqual(result.issue, .length)
      XCTAssertFalse(result.canSave)
      XCTAssertFalse(CommandValidation(command, in: [original], editing: original).canSave)
    }
    for command in [";x", fifty] {
      let result = CommandValidation(" \(command)\n", in: [])
      XCTAssertTrue(result.canSave)
      XCTAssertNil(result.issue)
      XCTAssertEqual(result.command, command)
    }
  }

  func testExactDuplicateBlocksCreationAndRenameEvenAfterAPrefixMatch() {
    let original = snippet(";old")
    let others = [snippet(";em", id: "two"), snippet(";email", id: "three")]
    let new = CommandValidation(" ;email ", in: others)
    XCTAssertFalse(new.canSave)
    XCTAssertEqual(new.issue, .duplicate)
    let rename = CommandValidation(";email", in: [original] + others, editing: original)
    XCTAssertFalse(rename.canSave)
    XCTAssertEqual(rename.issue, .duplicate)
    XCTAssertNil(CommandValidation(";Email", in: others).issue)
  }

  func testWarningsExplainWhichCommandMayExpandFirstWithoutBlockingSave() {
    for (input, existing) in [(";em", ";email"), (";email", ";em")] {
      let result = CommandValidation(input, in: [snippet(existing)])
      XCTAssertEqual(result.issue, .prefix(shorter: ";em", longer: ";email"))
      XCTAssertTrue(result.canSave)
    }
    XCTAssertNil(CommandValidation("email", in: [snippet(";email")]).issue)
  }

  func testEditingExcludesOwnTriggerEvenWhenRenamedToItsPrefix() {
    let original = snippet(";email")
    for input in [";email", ";em"] {
      let result = CommandValidation(input, in: [original], editing: original)
      XCTAssertNil(result.issue)
      XCTAssertTrue(result.canSave)
    }
  }

  func testContentOnlyEditPreservesLegacyTriggersVerbatim() {
    for command in ["x", String(repeating: "y", count: 51), ";space ", ";duplicate"] {
      let original = snippet(command)
      let library = [original, snippet(";duplicate", id: "other")]
      let result = CommandValidation(command, in: library, editing: original)
      XCTAssertTrue(result.canSave)
      XCTAssertEqual(result.command, command)
    }
  }

  func testReloadDistinguishesCategoryMovesFromReplacementOfEditorData() {
    let original = snippet(";email")
    var moved = original
    moved.categoryId = nil
    XCTAssertTrue(moved.hasSameEditorContent(as: original))
    XCTAssertFalse(snippet(";renamed").hasSameEditorContent(as: original))
    XCTAssertFalse(snippet(";email", content: "Updated").hasSameEditorContent(as: original))
    let file = RichContentItem(type: .file, data: "report.pdf", mimeType: "application/pdf")
    XCTAssertFalse(snippet(";email", items: [file]).hasSameEditorContent(as: original))
  }
}
