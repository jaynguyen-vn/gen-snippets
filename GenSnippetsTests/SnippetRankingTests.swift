import AppKit
import XCTest
@testable import GenSnippets

final class SnippetRankingTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        let name = "SnippetRankingTests.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults = suite
        addTeardownBlock { suite.removePersistentDomain(forName: name) }
    }

    func testSettingsAndRegistrationUseTheSameDefaultAndPreserveKeyCodeZero() throws {
        let suite = try XCTUnwrap(defaults)
        let shortcut = GlobalHotkeyManager.searchShortcut(in: suite)
        XCTAssertEqual(shortcut.keyCode, 14)
        XCTAssertEqual(shortcut.modifiers, [.option, .command])
        defaults.set(0, forKey: "SearchShortcutKeyCode")
        defaults.set(Int(NSEvent.ModifierFlags.control.rawValue), forKey: "SearchShortcutModifiers")
        let custom = GlobalHotkeyManager.searchShortcut(in: suite)
        XCTAssertEqual(custom.keyCode, 0)
        XCTAssertEqual(custom.modifiers, [.control])
    }

    private func snippet(_ id: String, _ command: String, text: String = "", description: String? = nil) -> Snippet {
        Snippet(_id: id, command: command, content: text, description: description,
                categoryId: nil, userId: nil, isDeleted: false, createdAt: nil, updatedAt: nil)
    }

    private func search(_ snippets: [Snippet], recent: [String] = []) -> SnippetRanking {
        SnippetRanking(snippets: snippets, recentCommands: recent, defaults: defaults)
    }

    func testFavoritesAppearOnceBeforeRecentAndUnusedSnippets() {
        let items = [snippet("1", ";never"), snippet("2", ";older"),
                     snippet("3", ";newer"), snippet("4", ";favorite")]
        let ranking = search(items, recent: [";newer", ";missing", ";favorite", ";older"])
        XCTAssertEqual(ranking.selectedSnippet?.id, "3")
        ranking.toggleFavorite("4")
        XCTAssertEqual(ranking.sections.map(\.id), [.favorites, .recent, .other])
        XCTAssertEqual(ranking.results.map(\.id), ["4", "3", "2", "1"])
        XCTAssertEqual(ranking.selectedSnippet?.id, "3")
        XCTAssertEqual(search(items, recent: [";newer"]).selectedSnippet?.id, "4")
    }

    func testFavoriteFollowsIDAcrossRenameWhileUsageFollowsCommand() {
        search([snippet("a", ";old")]).toggleFavorite("a")
        let items = [snippet("b", ";old"), snippet("a", ";new")]
        let ranking = search(items, recent: [";old"])
        XCTAssertEqual(ranking.sections.map(\.id), [.favorites, .recent])
        XCTAssertEqual(ranking.results.map(\.id), ["a", "b"])
        ranking.toggleFavorite("a")
        let restored = search(items, recent: [";old"])
        XCTAssertEqual(restored.sections.map(\.id), [.recent, .other])
        XCTAssertEqual(restored.results.map(\.id), ["b", "a"])
    }

    func testEditingSelectedSnippetWithoutChangingCountRefreshesInsertion() {
        let first = snippet("1", ";first")
        let ranking = search([first, snippet("2", ";second", text: "old")])
        ranking.move(by: 1)
        let edited = snippet("2", ";edited", text: "new")
        ranking.updateSnippets([edited, first])
        XCTAssertEqual(ranking.selectedSnippet, edited)
        XCTAssertEqual(ranking.selectedIndex, 0)
        ranking.updateSnippets([first, snippet("3", ";third")])
        XCTAssertEqual(ranking.selectedSnippet, first)
    }

    func testChangingQuerySelectsFirstCurrentMatchAndDropsStaleContent() {
        let first = snippet("1", ";hello", text: "First")
        let second = snippet("2", ";reply", text: "Hello")
        let third = snippet("3", ";template", description: "Hello there")
        let ranking = search([first, second, third], recent: [";reply"])
        ranking.toggleFavorite("3")
        ranking.query = "HELLO"
        XCTAssertEqual(ranking.results.map(\.id), ["3", "2", "1"])
        XCTAssertEqual(ranking.selectedSnippet, third)
        ranking.move(by: 1)
        XCTAssertEqual(ranking.selectedSnippet, second)
        ranking.updateSnippets([first, snippet("2", ";reply", text: "changed"), third])
        XCTAssertEqual(ranking.results, [third, first])
        XCTAssertEqual(ranking.selectedSnippet, third)
        ranking.query = "absent"
        ranking.move(by: -1)
        XCTAssertNil(ranking.selectedSnippet)
        XCTAssertTrue(ranking.sections.isEmpty)
        ranking.query = "first"
        XCTAssertEqual(ranking.selectedSnippet, first)
    }

    func testChangingAndClearingUsageKeepsSelectionAndNavigationInSync() {
        let items = [snippet("1", ";first"), snippet("2", ";second"), snippet("3", ";third")]
        let ranking = search(items)
        ranking.select("2")
        ranking.updateRecentCommands([";second", ";third"])
        XCTAssertEqual(ranking.selectedIndex, 0)
        ranking.move(by: -1)
        XCTAssertEqual(ranking.selectedSnippet, items[1])
        ranking.move(by: 1)
        XCTAssertEqual(ranking.selectedSnippet, items[2])
        ranking.updateRecentCommands([])
        XCTAssertEqual(ranking.results, items)
        ranking.move(by: 1)
        XCTAssertEqual(ranking.selectedSnippet, items[2])
        ranking.updateSnippets([])
        XCTAssertNil(ranking.selectedSnippet)
    }

    func testReturnOnlyReactivatesDestinationWhenGenSnippetsOwnsFocus() {
        XCTAssertEqual(QuickSearchSession.returnAction(frontmost: 1, target: 1, own: 2), .verifyTarget)
        XCTAssertEqual(QuickSearchSession.returnAction(frontmost: 2, target: 1, own: 2), .activateTarget)
        XCTAssertEqual(QuickSearchSession.returnAction(frontmost: 2, target: 2, own: 2), .verifyTarget)
        XCTAssertEqual(QuickSearchSession.returnAction(frontmost: 3, target: 1, own: 2), .cancel)
        XCTAssertEqual(QuickSearchSession.returnAction(frontmost: nil, target: 1, own: 2), .cancel)
    }

    func testReopeningSearchInvalidatesAnEarlierInsertionEvenInTheSameApp() {
        let oldSession = QuickSearchSession()
        var checkedInput = false
        let target = ExpansionTarget(application: .current)
            .withInputGuard { oldSession.isValid }
            .addingInputGuard {
                checkedInput = true
                return true
            }
        XCTAssertTrue(oldSession.isValid)
        oldSession.cancel()
        XCTAssertFalse(target.isCurrent)
        XCTAssertFalse(checkedInput, "An engine input check must not replace the session guard")
    }
}
