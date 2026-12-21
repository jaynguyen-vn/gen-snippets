import AppKit
import XCTest
@testable import GenSnippets

final class QuickSearchFocusTests: XCTestCase {
    private var searchPanel: NSWindow? {
        NSApp.windows.first { $0.title == "Snippet Search" && $0.isVisible }
    }

    override func tearDown() {
        searchPanel?.close()
        super.tearDown()
    }

    private func searchFieldIsFocused(in panel: NSWindow) -> Bool {
        guard let editor = panel.firstResponder as? NSTextView else { return false }
        return editor.delegate is NSTextField
    }

    private func waitForFocus(in panel: NSWindow, timeout: TimeInterval = 1) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if searchFieldIsFocused(in: panel) { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return searchFieldIsFocused(in: panel)
    }

    func testOpeningTheSearchPanelFocusesTheSearchField() throws {
        SnippetSearchWindowController.showSearchWindow()
        let panel = try XCTUnwrap(searchPanel)
        XCTAssertTrue(waitForFocus(in: panel), "first responder: \(String(describing: panel.firstResponder))")
    }

    func testOpeningTheSearchPanelCentersItOnScreen() throws {
        SnippetSearchWindowController.showSearchWindow()
        let panel = try XCTUnwrap(searchPanel)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let screen = try XCTUnwrap(panel.screen?.visibleFrame)
        let frame = panel.frame
        XCTAssertEqual(frame.size.width, 880, accuracy: 1, "frame: \(frame)")
        XCTAssertEqual(frame.midX, screen.midX, accuracy: 2, "frame: \(frame), screen: \(screen)")
        XCTAssertTrue(screen.contains(frame), "frame: \(frame), screen: \(screen)")
    }

    func testReshowingTheSearchPanelKeepsTheSearchFieldFocused() throws {
        SnippetSearchWindowController.showSearchWindow()
        let panel = try XCTUnwrap(searchPanel)
        XCTAssertTrue(waitForFocus(in: panel))
        panel.makeFirstResponder(nil)
        SnippetSearchWindowController.showSearchWindow()
        XCTAssertTrue(waitForFocus(in: panel), "first responder: \(String(describing: panel.firstResponder))")
    }
}
