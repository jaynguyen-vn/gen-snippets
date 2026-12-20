import XCTest
@testable import GenSnippets

final class ExpansionUndoTests: XCTestCase {
  private let start = DispatchTime(uptimeNanoseconds: 1_000_000)

  func testRangeUsesUTF16FromTheOriginalCaret() throws {
    let edit = try XCTUnwrap(ExpansionUndoEdit(
      command: ";hi", replacement: "A😀e\u{301}\n", insertion: NSRange(location: 7, length: 0)
    ))
    XCTAssertEqual(edit.range, NSRange(location: 7, length: 6))
    XCTAssertEqual(edit.caret, NSRange(location: 13, length: 0))
    XCTAssertTrue(edit.matches("A😀e\u{301}\n"))
  }

  func testReplacementMustMatchExactlyEvenForEquivalentUnicodeOfSameLength() throws {
    let edit = try XCTUnwrap(ExpansionUndoEdit(
      command: ";u", replacement: "\u{00C5}", insertion: NSRange(location: 0, length: 0)
    ))
    XCTAssertFalse(edit.matches("\u{212B}"))
    XCTAssertFalse(edit.matches("A"))
    XCTAssertFalse(edit.matches(nil))
  }

  func testSelectionMissingCaretOrEmptyReplacementCannotBeUndone() {
    for insertion in [
      NSRange(location: 2, length: 1), NSRange(location: -1, length: 0),
      NSRange(location: NSNotFound, length: 0), NSRange(location: NSNotFound - 1, length: 0)
    ] {
      XCTAssertNil(ExpansionUndoEdit(command: ";a", replacement: "ok", insertion: insertion))
    }
    let caret = NSRange(location: 0, length: 0)
    XCTAssertNil(ExpansionUndoEdit(command: ";a", replacement: "", insertion: caret))
    XCTAssertNil(ExpansionUndoEdit(command: "", replacement: "ok", insertion: caret))
  }

  func testEscapeConsumesOnlyOnePasteAndFollowingInputCancelsInFlightWork() throws {
    var state = ExpansionUndoState<String>()
    let generation = state.invalidate()
    XCTAssertNotNil(state.arm("first", for: generation, now: start))
    let request = try XCTUnwrap(state.take(now: start + .seconds(2)))
    XCTAssertEqual(request.record, "first")
    XCTAssertEqual(state.generation, request.generation)
    state.invalidate()
    XCTAssertNotEqual(state.generation, request.generation)
    XCTAssertNil(state.take(now: start + .seconds(2)))
  }

  func testEscapeOrOtherInputBeforePostingPreventsLateArming() {
    var state = ExpansionUndoState<String>()
    let first = state.invalidate()
    XCTAssertNil(state.take(now: start))
    XCTAssertNil(state.arm("first", for: first, now: start))
    let second = state.invalidate()
    let current = state.invalidate()
    XCTAssertNotNil(state.arm("current", for: current, now: start))
    XCTAssertNil(state.arm("second", for: second, now: start))
    XCTAssertEqual(state.take(now: start)?.record, "current")
    XCTAssertNil(state.take(now: start))
  }

  func testInputAfterPasteDiscardsUndoBeforeEscape() {
    var state = ExpansionUndoState<String>()
    let generation = state.invalidate()
    XCTAssertNotNil(state.arm("first", for: generation, now: start))
    state.invalidate()
    XCTAssertNil(state.take(now: start + .milliseconds(100)))
  }

  func testExpirationDoesNotDependOnTimerDelivery() {
    var state = ExpansionUndoState<String>()
    let generation = state.invalidate()
    XCTAssertEqual(state.arm("expired", for: generation, now: start), start + .seconds(3))
    XCTAssertNil(state.take(now: start + .seconds(3)))
  }
}
