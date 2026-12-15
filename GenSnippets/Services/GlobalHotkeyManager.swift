import AppKit
import Carbon

class GlobalHotkeyManager: ObservableObject {
    static let shared = GlobalHotkeyManager()

    /// Why the search shortcut runs on the NSEvent fallback instead of a Carbon hot key. The
    /// fallback only observes keystrokes, so the shortcut also reaches the frontmost app.
    enum FallbackReason: Equatable {
        /// No ⌘, ⌃ or ⌥: as a hot key it would swallow ordinary typing (Shift+E eats every "E").
        case noPrimaryModifier
        /// InstallEventHandler or RegisterEventHotKey returned this status.
        case registrationFailed(OSStatus)
    }

    /// nil while the Carbon hot key holds the shortcut. Only written on the main thread.
    @Published private(set) var fallbackReason: FallbackReason?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?
    private var hotkeyCheckTimer: Timer?
    // In-memory instead of UserDefaults — avoids a disk write on every 30s periodic check.
    private var lastHotkeyRegistration: Date?

    private var shortcutObserver: Any?

    private init() {
        // Listen for shortcut updates with proper observer storage
        shortcutObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("UpdateSearchShortcut"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateShortcut()
        }

        // Start timer to periodically check and re-register hotkeys if needed
        startHotkeyCheckTimer()
    }
    
    deinit {
        // Capture timer reference to avoid sync deadlock
        let timer = hotkeyCheckTimer
        hotkeyCheckTimer = nil

        // Invalidate timer on main thread without blocking
        if Thread.isMainThread {
            timer?.invalidate()
        } else {
            DispatchQueue.main.async {
                timer?.invalidate()
            }
        }

        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
        }

        // Remove event monitors
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }

        // Remove notification observer
        if let observer = shortcutObserver {
            NotificationCenter.default.removeObserver(observer)
            shortcutObserver = nil
        }
    }
    
    func setupGlobalHotkey() {
        // Request accessibility permissions if needed
        let options = NSDictionary(object: kCFBooleanTrue as Any,
                                   forKey: kAXTrustedCheckOptionPrompt.takeUnretainedValue() as NSString) as CFDictionary
        AXIsProcessTrustedWithOptions(options)
        
        registerHotkey()
    }
    
    private func registerHotkey() {
        unregisterHotkey()

        // Get custom shortcut from UserDefaults. Detect "not set" via object(forKey:) == nil rather
        // than keyCode == 0 — keyCode 0 is the letter A, so that sentinel made A unusable as a
        // custom shortcut key.
        let hasCustomKeyCode = UserDefaults.standard.object(forKey: "SearchShortcutKeyCode") != nil
        let finalKeyCode = hasCustomKeyCode ? UserDefaults.standard.integer(forKey: "SearchShortcutKeyCode") : 14 // Default: E key (keyCode 14)
        let modifierValue = UserDefaults.standard.integer(forKey: "SearchShortcutModifiers")
        let finalModifiers = modifierValue == 0 ? [NSEvent.ModifierFlags.option, NSEvent.ModifierFlags.command] : NSEvent.ModifierFlags(rawValue: UInt(modifierValue))

        // A Carbon hot key swallows the keystroke. The NSEvent global monitor below only observes
        // it, so the frontmost app still receives the key: a terminal that reports keys as CSI-u
        // escape sequences hands Ctrl+Cmd+E to the shell, which prints stray text like `1;5u`.
        fallbackReason = registerCarbonHotKey(keyCode: finalKeyCode, modifiers: finalModifiers)
        if fallbackReason == nil {
            return
        }

        // Fallback when macOS refuses the hot key or the combo would swallow plain typing.
        // Settings warns about it through `fallbackReason`.
        globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.matchesShortcut(event: event, keyCode: finalKeyCode, modifiers: finalModifiers) == true {
                DispatchQueue.main.async {
                    SnippetSearchWindowController.showSearchWindow()
                }
                // Note: Global monitors can't consume events, but we handle it in local monitor
            }
        }

        // Also add local monitor for when app is active
        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if self?.matchesShortcut(event: event, keyCode: finalKeyCode, modifiers: finalModifiers) == true {
                SnippetSearchWindowController.showSearchWindow()
                return nil // Consume the event
            }
            return event
        }
    }
    
    /// Returns nil once the Carbon hot key is registered, otherwise why it was not.
    private func registerCarbonHotKey(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> FallbackReason? {
        guard !modifiers.isDisjoint(with: [.command, .control, .option]) else { return .noPrimaryModifier }

        if hotKeyHandlerRef == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                          eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(),
                                             GlobalHotkeyManager.hotKeyHandler,
                                             1, &eventType, nil, &hotKeyHandlerRef)
            guard status == noErr else {
                print("[GlobalHotkeyManager] InstallEventHandler failed: \(status)")
                hotKeyHandlerRef = nil
                return .registrationFailed(status)
            }
        }

        var carbonModifiers: UInt32 = 0
        if modifiers.contains(.command) { carbonModifiers |= UInt32(cmdKey) }
        if modifiers.contains(.option) { carbonModifiers |= UInt32(optionKey) }
        if modifiers.contains(.control) { carbonModifiers |= UInt32(controlKey) }
        if modifiers.contains(.shift) { carbonModifiers |= UInt32(shiftKey) }

        let hotKeyID = EventHotKeyID(signature: GlobalHotkeyManager.hotKeySignature, id: 1)
        let status = RegisterEventHotKey(UInt32(keyCode), carbonModifiers, hotKeyID,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else {
            print("[GlobalHotkeyManager] RegisterEventHotKey failed (\(status)), falling back to event monitors")
            hotKeyRef = nil
            return .registrationFailed(status)
        }
        return nil
    }

    private func unregisterHotkey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let monitor = globalEventMonitor {
            NSEvent.removeMonitor(monitor)
            globalEventMonitor = nil
        }
        if let monitor = localEventMonitor {
            NSEvent.removeMonitor(monitor)
            localEventMonitor = nil
        }
    }

    private static let hotKeySignature: OSType = 0x47_53_4E_50 // 'GSNP'

    private static let hotKeyHandler: EventHandlerUPP = { _, event, _ in
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(event,
                                       EventParamName(kEventParamDirectObject),
                                       EventParamType(typeEventHotKeyID),
                                       nil,
                                       MemoryLayout<EventHotKeyID>.size,
                                       nil,
                                       &hotKeyID)
        guard status == noErr, hotKeyID.signature == GlobalHotkeyManager.hotKeySignature else {
            return OSStatus(eventNotHandledErr)
        }
        DispatchQueue.main.async {
            SnippetSearchWindowController.showSearchWindow()
        }
        return noErr
    }

    private func matchesShortcut(event: NSEvent, keyCode: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        let eventModifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        return Int(event.keyCode) == keyCode && eventModifiers == modifiers
    }
    
    private func updateShortcut() {
        registerHotkey()
    }
    
    private func startHotkeyCheckTimer() {
        // Ensure timer operations happen on main thread
        let setupTimer = { [weak self] in
            self?.hotkeyCheckTimer?.invalidate()
            self?.hotkeyCheckTimer = nil

            // Reduced frequency from 5s to 30s to minimize overhead
            self?.hotkeyCheckTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
                self?.checkAndReregisterHotkeysIfNeeded()
            }
        }

        if Thread.isMainThread {
            setupTimer()
        } else {
            DispatchQueue.main.async {
                setupTimer()
            }
        }
    }
    
    private func checkAndReregisterHotkeysIfNeeded() {
        // A Carbon hot key stays live until unregistered and needs no Accessibility permission.
        // Only the NSEvent fallback can go deaf (e.g. permission granted after launch), and a
        // refresh also retries Carbon in case its earlier failure was transient.
        guard hotKeyRef == nil else { return }

        // NSEvent monitors don't have a direct way to check if they're still active,
        // but we can test if they're working by checking if the monitors are nil
        // or by periodically re-registering them to ensure they stay active
        
        // If monitors are nil, re-register
        if globalEventMonitor == nil || localEventMonitor == nil {
            print("[GlobalHotkeyManager] ⚠️ Hotkey monitors were nil, re-registering...")
            registerHotkey()
        }
        
        // Re-register only every 5 minutes to reduce overhead (was 30 seconds)
        let now = Date()
        if let lastRegistration = lastHotkeyRegistration {
            if now.timeIntervalSince(lastRegistration) > 300 { // 5 minutes
                print("[GlobalHotkeyManager] 🔄 Refreshing hotkey registration...")
                registerHotkey()
                lastHotkeyRegistration = now
            }
        } else {
            lastHotkeyRegistration = now
        }
    }
}