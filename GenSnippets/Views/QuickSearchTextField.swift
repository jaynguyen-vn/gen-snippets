import SwiftUI

struct QuickSearchTextField: NSViewRepresentable {
    @Binding var text: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    /// SwiftUI hands first responder to its own key-view proxy whenever the panel becomes
    /// key, so focusing the field once at creation is lost. The field takes focus back on
    /// every become-key, one turn later so SwiftUI's own handling has already run.
    final class FocusingTextField: NSTextField {
        private var keyObserver: NSObjectProtocol?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
            keyObserver = nil
            guard let window else { return }
            keyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in self?.focusSoon() }
            if window.isKeyWindow { focusSoon() }
        }

        func focusSoon() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.isKeyWindow,
                      self.currentEditor() == nil else { return }
                window.makeFirstResponder(self)
            }
        }

        /// The panel is already key when the shortcut is pressed again, so no become-key
        /// notification arrives; the controller asks the field directly.
        static func focus(in view: NSView) {
            if let field = view as? FocusingTextField { return field.focusSoon() }
            view.subviews.forEach { focus(in: $0) }
        }

        deinit {
            if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        }
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusingTextField()
        field.placeholderString = "Search snippets..."
        field.stringValue = text
        field.isBordered = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 14)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }

        // AppKit gives the shared field editor first responder status while typing.
        // Refocusing it on each change would reset the selection and disrupt IME input.
        guard field.currentEditor() == nil else { return }
        DispatchQueue.main.async {
            guard let panel = field.window, panel.isKeyWindow, field.currentEditor() == nil else { return }
            panel.makeFirstResponder(field)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: QuickSearchTextField

        init(_ parent: QuickSearchTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
            case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)):
                parent.onMove(1)
            case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)):
                parent.onMove(-1)
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
            default:
                return false
            }
            return true
        }
    }
}
