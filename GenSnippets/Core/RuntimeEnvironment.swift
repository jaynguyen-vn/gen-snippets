import Foundation

/// Facts about how this process was started.
enum RuntimeEnvironment {

    /// True when a test bundle is loaded into this process.
    ///
    /// The unit-test target is hosted by the app (`TEST_HOST`), so AppKit runs the normal
    /// launch sequence during `xcodebuild test`. Launch-time side effects must be skipped
    /// there, because each one reaches outside the process:
    ///
    /// - the CGEvent tap would expand snippets a second time alongside an installed copy
    /// - the Accessibility alert is modal and would stall the run
    /// - the global hotkey registration would swallow the shortcut system-wide
    /// - the orphaned-content sweep deletes files in the real user's RichContent directory
    static let isRunningTests: Bool = {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil { return true }
        if env["XCTestBundlePath"] != nil { return true }
        return NSClassFromString("XCTestCase") != nil
    }()
}
