import AppKit
import Combine
import SwiftUI

/// The engine can still be preparing an insertion when another nonactivating panel
/// opens. In that case even a matching frontmost PID no longer describes the target.
final class QuickSearchSession {
    enum ReturnAction {
        case verifyTarget, activateTarget, cancel
    }

    private let lock = NSLock()
    private var cancelled = false

    var isValid: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    static func returnAction(frontmost: pid_t?, target: pid_t, own: pid_t) -> ReturnAction {
        if frontmost == target { return .verifyTarget }
        if frontmost == own { return .activateTarget }
        return .cancel
    }
}

final class SnippetSearchWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: SnippetSearchWindowController?
    private static var lastSession: QuickSearchSession?
    private static var pendingActivation: AnyCancellable?
    private var target: ExpansionTarget?
    private var focusMatches: (() -> Bool)?

    private convenience init(target: ExpansionTarget?) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 600),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        self.init(window: panel)
        self.target = target
        focusMatches = target?.captureFocus()
        let view = ModernSnippetSearchView(
            onInsert: { [weak self] snippet in self?.dismiss(inserting: snippet) },
            onCancel: { [weak self] in self?.dismiss() }
        )
        panel.contentViewController = NSHostingController(rootView: view)
        panel.title = "Snippet Search"
        panel.minSize = NSSize(width: 800, height: 500)
        panel.delegate = self
        // Assigning the hosting controller shrinks the panel to the SwiftUI view's size before
        // its first layout. Centering that tiny frame and letting layout grow it afterwards
        // pins the bottom-left corner at the screen's center, so size it first.
        panel.setContentSize(NSSize(width: 880, height: 600))
        panel.center()
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
    }

    static func showSearchWindow() {
        if let panel = shared?.window, panel.isVisible {
            panel.orderFrontRegardless()
            panel.makeKey()
            if let content = panel.contentView { QuickSearchTextField.FocusingTextField.focus(in: content) }
            return
        }

        pendingActivation = nil
        lastSession?.cancel()
        let session = QuickSearchSession()
        lastSession = session
        let target = ExpansionTarget.capture()?.withInputGuard { session.isValid }
        ExpansionPreferences.shared.searchVisible = true
        hideMainWindowsIfNeeded()
        let controller = SnippetSearchWindowController(target: target)
        shared = controller
        controller.window?.orderFrontRegardless()
        controller.window?.makeKey()
        DispatchQueue.main.async {
            guard shared === controller else { return }
            hideMainWindowsIfNeeded()
        }
    }

    private static func hideMainWindowsIfNeeded() {
        guard (NSApp.delegate as? AppDelegate)?.isRunningInBackground == true else { return }
        for window in NSApp.windows where !(window is NSPanel) && window.className != "NSStatusBarWindow" {
            window.orderOut(nil)
        }
    }

    private func dismiss(inserting snippet: Snippet? = nil) {
        guard Self.shared === self, let panel = window, panel.isKeyWindow else { return }
        panel.close()
        guard let target = target, !target.application.isTerminated else { return }

        let verifyFocus = focusMatches
        Self.pendingActivation = target.returnFromPanel { returned in
            guard returned, let snippet, verifyFocus?() == true else { return }
            TextReplacementService.shared.insertSnippetDirectly(snippet, target: target)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard Self.shared === self else { return }
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        guard Self.shared === self else { return }
        Self.shared = nil
        ExpansionPreferences.shared.searchVisible = false
    }
}
