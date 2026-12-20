import Carbon
import CoreGraphics
import XCTest
@testable import GenSnippets

final class CommandMatcherTests: XCTestCase {
  private func snippet(_ command: String, content: String = "expanded") -> Snippet {
    Snippet(
      _id: command, command: command, content: content, description: nil, categoryId: nil,
      userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil
    )
  }

  func testLongestSuffixWinsInEitherInsertionOrder() {
    let short = snippet("sig")
    let long = snippet(";sig")
    for commands in [[short, long], [long, short]] {
      let matcher = CommandMatcher(commands)
      XCTAssertEqual(matcher.longestSuffixMatch(in: "text ;sig"), long)
      XCTAssertEqual(matcher.longestSuffixMatch(in: "text sig"), short)
      XCTAssertNil(matcher.longestSuffixMatch(in: ";sig "))
      XCTAssertNil(matcher.longestSuffixMatch(in: ";SIG"))
    }
  }

  func testEmptyCommandNeverMatchesAndDuplicateUsesLatestContent() {
    let matcher = CommandMatcher([snippet(""), snippet(";sig"), snippet(";sig", content: "new")])
    XCTAssertNil(matcher.longestSuffixMatch(in: ""))
    XCTAssertNil(matcher.longestSuffixMatch(in: "other"))
    XCTAssertEqual(matcher.longestSuffixMatch(in: ";sig")?.content, "new")
    XCTAssertEqual(matcher.contentByCommand[";sig"], "new")
  }

  func testComposedAndDecomposedVietnameseMatchByCharacter() {
    let command = snippet(";ế")
    let matcher = CommandMatcher([command])
    var buffer = InputBuffer()
    XCTAssertFalse(buffer.record(keyCode: 41, characters: ";", at: 1))
    XCTAssertTrue(buffer.record(keyCode: 14, characters: "e\u{302}\u{301}", at: 2))
    XCTAssertEqual(buffer.text.count, 2)
    XCTAssertEqual(matcher.longestSuffixMatch(in: buffer.text), command)
  }

  func testMultiCharacterInputDropsOnlyOverflowAndRetainsMaximumLengthCommand() {
    let command = snippet(";" + String(repeating: "a", count: 49))
    var buffer = InputBuffer()
    XCTAssertTrue(buffer.record(keyCode: 1, characters: "prefix ;", at: 0))
    XCTAssertTrue(buffer.record(keyCode: 0, characters: String(repeating: "a", count: 49), at: 1))
    XCTAssertEqual(buffer.text, command.command)
    XCTAssertEqual(CommandMatcher([command]).longestSuffixMatch(in: buffer.text), command)
  }

  func testBackspaceRecoversOvershootForPhysicalAndInputMethodEvents() {
    let command = snippet(";sig")
    for (keyCode, characters) in [(kVK_Delete, ""), (kVK_ANSI_A, "\u{08}"), (kVK_ANSI_A, "\u{7f}")] {
      var buffer = InputBuffer()
      XCTAssertTrue(buffer.record(keyCode: 1, characters: ";sigx", at: 0))
      XCTAssertTrue(buffer.record(keyCode: CGKeyCode(keyCode), characters: characters, at: 1))
      XCTAssertEqual(CommandMatcher([command]).longestSuffixMatch(in: buffer.text), command)
    }
  }

  func testFifteenSecondsOfInactivityExpireBothTypingAndBackspace() {
    var buffer = InputBuffer()
    XCTAssertTrue(buffer.record(keyCode: 1, characters: ";si", at: 0))
    XCTAssertTrue(buffer.record(keyCode: 2, characters: "g", at: 14.9))
    XCTAssertEqual(buffer.text, ";sig")
    XCTAssertFalse(buffer.record(keyCode: 2, characters: "g", at: 30))
    XCTAssertEqual(buffer.text, "g")
    XCTAssertTrue(buffer.record(keyCode: 1, characters: ";sigx", at: 31))
    XCTAssertFalse(buffer.record(keyCode: CGKeyCode(kVK_Delete), characters: "", at: 46))
    XCTAssertEqual(buffer.text, "")
  }

  func testResetClearsPrefixAndDuplicateTracking() {
    var buffer = InputBuffer()
    XCTAssertFalse(buffer.record(keyCode: 0, characters: "a", at: 1))
    buffer.reset()
    XCTAssertFalse(buffer.record(keyCode: 0, characters: "a", at: 1.001))
    XCTAssertEqual(buffer.text, "a")
    XCTAssertTrue(buffer.record(keyCode: 1, characters: "b", at: 1.1))
    XCTAssertEqual(buffer.text, "ab")
  }

  func testInputMethodDuplicatesAreIgnoredButSystemAutorepeatIsRetained() {
    var buffer = InputBuffer()
    XCTAssertFalse(buffer.record(keyCode: 0, characters: "a", at: 1))
    XCTAssertFalse(buffer.record(keyCode: 0, characters: "a", at: 1.003))
    XCTAssertFalse(buffer.record(keyCode: 1, characters: "a", at: 1.01))
    XCTAssertTrue(buffer.record(keyCode: 1, characters: "a", isAutorepeat: true, at: 1.015))
    XCTAssertEqual(buffer.text, "aa")
  }

  func testCaretNavigationAndShortcutsBreakTheTypedSuffix() {
    let boundaries = [
      kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow, kVK_Home, kVK_End,
      kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape
    ]
    for code in boundaries {
      XCTAssertTrue(InputBuffer.isBoundary(keyCode: CGKeyCode(code), flags: []))
    }
    XCTAssertTrue(InputBuffer.isBoundary(keyCode: CGKeyCode(kVK_Delete), flags: .maskAlternate))
    XCTAssertTrue(InputBuffer.isBoundary(keyCode: CGKeyCode(kVK_ANSI_V), flags: .maskCommand))
    XCTAssertTrue(InputBuffer.isBoundary(keyCode: CGKeyCode(kVK_ANSI_V), flags: [.maskCommand, .maskShift]))
    XCTAssertTrue(InputBuffer.isBoundary(keyCode: CGKeyCode(kVK_ANSI_A), flags: .maskControl))
    XCTAssertFalse(InputBuffer.isBoundary(keyCode: CGKeyCode(kVK_Delete), flags: []))
    XCTAssertFalse(InputBuffer.isBoundary(keyCode: CGKeyCode(kVK_ANSI_A), flags: .maskShift))
  }
}
