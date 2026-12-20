import AppKit
import XCTest
@testable import GenSnippets

final class ExpansionPreferencesTests: XCTestCase {
  private var defaults: UserDefaults!
  private let editor = "com.example.editor"

  override func setUpWithError() throws {
    let name = "ExpansionPreferencesTests.\(UUID().uuidString)"
    let suite = try XCTUnwrap(UserDefaults(suiteName: name))
    defaults = suite
    addTeardownBlock { suite.removePersistentDomain(forName: name) }
  }

  private func preferences(onReset: @escaping () -> Void = {}) -> ExpansionPreferences {
    ExpansionPreferences(defaults: defaults, ownBundleID: "com.example.snippets", resetInputBuffer: onReset)
  }

  func testSwitchingBetweenAllowedAppsStillClearsPartialCommands() {
    var resets = 0
    let policy = preferences { resets += 1 }
    XCTAssertFalse(policy.allowsTyping)
    policy.activate(bundleID: editor, processID: 41)
    XCTAssertTrue(policy.allowsTyping)
    policy.activate(bundleID: "com.example.mail", processID: 42)
    XCTAssertTrue(policy.allowsTyping)
    XCTAssertEqual(resets, 2)
    policy.activate(bundleID: "com.example.snippets", processID: 43)
    XCTAssertFalse(policy.allowsTyping)
    policy.activate(bundleID: nil, processID: -1)
    XCTAssertFalse(policy.allowsTyping)
  }

  func testMatchIsRejectedWhenTheFrontmostAppChangedBeforeNotification() throws {
    let policy = preferences()
    let target = NSRunningApplication.current
    let id = try XCTUnwrap(target.bundleIdentifier)
    let pid = target.processIdentifier
    policy.activate(bundleID: id, processID: pid + 1)
    XCTAssertTrue(policy.allowsTyping)
    XCTAssertFalse(policy.allowsTyping(in: target))
    policy.activate(bundleID: editor, processID: pid)
    XCTAssertFalse(policy.allowsTyping(in: target))
    policy.activate(bundleID: id, processID: pid)
    XCTAssertTrue(policy.allowsTyping(in: target))
    policy.pause()
    XCTAssertFalse(policy.allowsTyping(in: target))
  }

  func testQuickSearchClearsPartialCommandsAndClosingItRespectsExclusions() {
    var resets = 0
    let policy = preferences { resets += 1 }
    policy.activate(bundleID: editor, processID: 41)
    policy.searchVisible = true
    XCTAssertFalse(policy.allowsTyping)
    policy.searchVisible = false
    XCTAssertTrue(policy.allowsTyping)
    XCTAssertEqual(resets, 3)
    policy.searchVisible = true
    policy.exclude(bundleID: editor)
    policy.searchVisible = false
    XCTAssertFalse(policy.allowsTyping)
  }

  func testAddingAndRemovingAnExclusionTakesEffectImmediatelyAndSurvivesRelaunch() {
    let policy = preferences()
    policy.activate(bundleID: editor, processID: 41)
    policy.exclude(bundleID: editor)
    policy.exclude(bundleID: editor)
    XCTAssertFalse(policy.allowsTyping)
    let restored = preferences()
    XCTAssertEqual(restored.excludedBundleIDs, [editor])
    restored.activate(bundleID: "com.example.mail", processID: 42)
    XCTAssertTrue(restored.allowsTyping)
    restored.activate(bundleID: editor, processID: 41)
    XCTAssertFalse(restored.allowsTyping)
    restored.removeExclusion(bundleID: editor)
    XCTAssertTrue(restored.allowsTyping)
    XCTAssertTrue(preferences().excludedBundleIDs.isEmpty)
  }

  func testTimedPauseExpiresOnlyAtTheSavedDeadlineAndClearsTheBuffer() {
    let deadline = Date().addingTimeInterval(5 * 60)
    let policy = preferences()
    policy.activate(bundleID: editor, processID: 41)
    policy.pause(until: deadline)
    XCTAssertFalse(policy.allowsTyping)
    var resets = 0
    let restored = preferences { resets += 1 }
    restored.activate(bundleID: editor, processID: 41)
    restored.refreshPause(at: deadline.addingTimeInterval(-1))
    XCTAssertFalse(restored.allowsTyping)
    restored.refreshPause(at: deadline)
    XCTAssertTrue(restored.allowsTyping)
    XCTAssertEqual(resets, 2)
    XCTAssertNil(preferences().pausedUntil)
  }

  func testExpiredPauseIsDiscardedAtLaunch() {
    defaults.set(Date.distantPast, forKey: "ExpansionPausedUntil")
    let policy = preferences()
    policy.activate(bundleID: editor, processID: 41)
    XCTAssertTrue(policy.allowsTyping)
    XCTAssertNil(defaults.object(forKey: "ExpansionPausedUntil"))
  }

  func testIndefinitePauseSurvivesRelaunchAndResumeStillRespectsExclusions() {
    let policy = preferences()
    policy.pause(until: Date().addingTimeInterval(30 * 60))
    policy.pause()
    let restored = preferences()
    restored.activate(bundleID: editor, processID: 41)
    restored.refreshPause(at: Date().addingTimeInterval(60 * 60))
    XCTAssertEqual(restored.pausedUntil, .distantFuture)
    XCTAssertFalse(restored.allowsTyping)
    restored.exclude(bundleID: editor)
    restored.resume()
    XCTAssertFalse(restored.allowsTyping)
    restored.removeExclusion(bundleID: editor)
    XCTAssertTrue(restored.allowsTyping)
    XCTAssertNil(preferences().pausedUntil)
  }
}
