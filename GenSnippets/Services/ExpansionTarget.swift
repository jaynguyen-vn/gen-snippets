import AppKit
import Carbon
import Combine

/// A paste belongs to the process that started the expansion, even across a modal prompt.
struct ExpansionTarget {
    let application: NSRunningApplication
    private var guardInput: () -> Bool = { true }

    init(application: NSRunningApplication) {
        self.application = application
    }

    static func capture() -> ExpansionTarget? {
        guard let application = NSWorkspace.shared.frontmostApplication else { return nil }
        return ExpansionTarget(application: application)
    }

    func withInputGuard(_ check: @escaping () -> Bool) -> Self {
        var copy = self
        copy.guardInput = check
        return copy
    }

    func addingInputGuard(_ check: @escaping () -> Bool) -> Self {
        withInputGuard { guardInput() && check() }
    }

    /// A prompt can temporarily move focus. If the target exposes a focused UI element,
    /// verify it again on return. Never read the text or ask for Accessibility permission here.
    func captureFocus() -> () -> Bool {
        guard AXIsProcessTrusted(), application != .current else { return { true } }
        let app = AXUIElementCreateApplication(application.processIdentifier)
        guard AXUIElementSetMessagingTimeout(app, 0.025) == .success else { return { true } }
        func focusedElement() -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return value
        }
        guard let original = focusedElement() else { return { true } }
        return {
            guard let current = focusedElement() else { return false }
            return CFEqual(original, current)
        }
    }

    /// Wait for the original process to regain focus. Never take it from an unrelated app.
    func returnFromPanel(completion: @escaping (Bool) -> Void) -> AnyCancellable? {
        let workspace = NSWorkspace.shared
        let action = QuickSearchSession.returnAction(
            frontmost: workspace.frontmostApplication?.processIdentifier,
            target: application.processIdentifier, own: NSRunningApplication.current.processIdentifier
        )
        guard action == .activateTarget, !application.isTerminated else {
            DispatchQueue.main.async { completion(action == .verifyTarget && isCurrent) }
            return nil
        }
        let pending = workspace.notificationCenter
            .publisher(for: NSWorkspace.didActivateApplicationNotification)
            .first()
            .receive(on: DispatchQueue.main)
            .timeout(.seconds(1), scheduler: DispatchQueue.main)
            .map { notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                return app?.processIdentifier == application.processIdentifier && isCurrent
            }
            .replaceEmpty(with: false)
            .sink(receiveValue: completion)
        guard application.activate(options: .activateIgnoringOtherApps) else {
            pending.cancel()
            DispatchQueue.main.async { completion(false) }
            return nil
        }
        return pending
    }

    var isCurrent: Bool {
        guard guardInput(), !IsSecureEventInputEnabled(), !application.isTerminated else { return false }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier
    }
}
