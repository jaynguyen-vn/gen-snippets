import Foundation
import Combine
import AppKit
import Carbon
import CoreGraphics
import os

final class TextReplacementService {
    static let shared = TextReplacementService()

    // Build snapshots in order, away from the tap. Only publication and input state take the lock.
    private let snippetQueue = DispatchQueue(label: "com.gensnippets.snippets")
    private let bufferLock = NSLock()
    private var matcher = CommandMatcher()
    private var inputBuffer = InputBuffer()
    private var inputRevision: UInt64 = 0
    private enum ExpansionPhase { case idle, deleting, inserting }
    private var phase = ExpansionPhase.idle

    // Cache compiled regex
    private static let keywordRegex = try? NSRegularExpression(pattern: "\\{([^}]+)\\}", options: [])

    // Cached DateFormatters for performance (creating DateFormatter is expensive)
    private static let dateFormatterDDMM: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM"
        return formatter
    }()
    private static let dateFormatterDDMMYYYY: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM/yyyy"
        return formatter
    }()
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    private static let timeFormatterShort: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
    private static let dateFormatterISO: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    private static let dateFormatterUS: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd/yyyy"
        return formatter
    }()
    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE"
        return formatter
    }()
    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM"
        return formatter
    }()
    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter
    }()
    private static let iso8601Formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter
    }()

    private var cancellables = Set<AnyCancellable>()
    private var isMonitoring = false
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var deadKeyState: UInt32 = 0
    private var selfReference: Unmanaged<TextReplacementService>?
    private var eventTapCheckTimer: Timer?
    private var eventTapDisabledCount = 0
    private var lastDisabledTime: Date?
    private var callbackExecutionTimes: [TimeInterval] = []
    private var callbackTimesLock = os_unfair_lock() // Protect cross-thread access
    private let maxExecutionTimesCount = 50 // Limit array size to prevent memory growth

    private var cachedEventSource: CGEventSource?

    // App Nap assertion held for the entire monitoring lifetime. As a menu-bar app with no
    // visible window, GenSnippets is a prime App Nap target: after idle, macOS throttles its
    // timers/QoS and lets its pasteboard-server XPC connection go dormant, so the async
    // NSPasteboard write hasn't propagated cross-process when Cmd+V fires — pasting stale
    // clipboard content. A real-time keyboard-interception utility must never be napped.
    // It must, however, let the Mac fall asleep: this only opts out of App Nap, never of
    // idle system sleep (see beginActivityAssertion).
    private var activityToken: NSObjectProtocol?

    private init() {
        cachedEventSource = CGEventSource(stateID: .hidSystemState)

        // Use weak self in publisher to avoid retain cycles
        NotificationCenter.default.publisher(for: NSNotification.Name("SnippetsUpdated"))
            .sink { [weak self] notification in
                guard let self = self else { return }
                if let snippets = notification.object as? [Snippet] {
                    self.updateSnippets(snippets)
                }
            }
            .store(in: &cancellables)
    }

    deinit {
        // Capture timer reference before cleanup to avoid sync deadlock
        let eventTapTimer = eventTapCheckTimer

        // Clear our reference first
        eventTapCheckTimer = nil

        // Invalidate timer on main thread without blocking
        // This is safe because Timer retains itself until invalidated
        if Thread.isMainThread {
            eventTapTimer?.invalidate()
        } else {
            DispatchQueue.main.async {
                eventTapTimer?.invalidate()
            }
        }

        stopMonitoring()

        // Cancel all Combine subscriptions
        cancellables.forEach { $0.cancel() }
        cancellables.removeAll()

        // Clear all cached data
        cachedEventSource = nil
    }

    private func setupKeyMonitor() {
        let trusted = AXIsProcessTrusted()
        if !trusted {
            print("[TextReplacementService] ❌ Need accessibility permissions")
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
            return
        }

        print("[TextReplacementService] ✅ Has accessibility permissions")

        selfReference = Unmanaged.passRetained(self)

        let eventTypes: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let eventMask = eventTypes.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let eventTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { proxy, type, event, refcon in
                guard let refcon = refcon else {
                    return Unmanaged.passUnretained(event)
                }

                let service = Unmanaged<TextReplacementService>.fromOpaque(refcon).takeUnretainedValue()

                // Handle event tap being disabled by system
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    service.resetInputBuffer()
                    service.eventTapDisabledCount += 1
                    service.lastDisabledTime = Date()
                    let disabledType = type == .tapDisabledByTimeout ? "TIMEOUT" : "USER_INPUT"
                    print("[TextReplacementService] 🔴 Event tap disabled by \(disabledType)! Count: \(service.eventTapDisabledCount), Time: \(Date())")

                    // Log average callback execution time
                    os_unfair_lock_lock(&service.callbackTimesLock)
                    if !service.callbackExecutionTimes.isEmpty {
                        let avgTime = service.callbackExecutionTimes.reduce(0, +) / Double(service.callbackExecutionTimes.count)
                        service.callbackExecutionTimes.removeAll()
                        os_unfair_lock_unlock(&service.callbackTimesLock)
                        print("[TextReplacementService] ⏱️ Avg callback time: \(String(format: "%.3f", avgTime * 1000))ms")
                    } else {
                        os_unfair_lock_unlock(&service.callbackTimesLock)
                    }

                    if let tap = service.eventTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                        print("[TextReplacementService] ✅ Event tap re-enabled")
                    }
                    return Unmanaged.passUnretained(event)
                }

                if type == .keyDown {
                    let startTime = CFAbsoluteTimeGetCurrent()
                    defer {
                        let executionTime = CFAbsoluteTimeGetCurrent() - startTime
                        os_unfair_lock_lock(&service.callbackTimesLock)
                        service.callbackExecutionTimes.append(executionTime)
                        if service.callbackExecutionTimes.count > service.maxExecutionTimesCount {
                            service.callbackExecutionTimes.removeFirst(service.callbackExecutionTimes.count - service.maxExecutionTimesCount)
                        }
                        os_unfair_lock_unlock(&service.callbackTimesLock)
                        if executionTime > 0.01 { // Log if takes more than 10ms
                            print("[TextReplacementService] ⚠️ Slow callback: \(String(format: "%.3f", executionTime * 1000))ms")
                        }
                    }

                    if service.handleKeyDown(event) { return nil }
                } else {
                    // A mouse down can change the insertion point even inside the same field.
                    service.resetInputBuffer()
                }

                return Unmanaged.passUnretained(event)
            },
            userInfo: selfReference?.toOpaque()
        ) else {
            selfReference?.release()
            selfReference = nil
            print("[TextReplacementService] ❌ Failed to create event tap")
            return
        }

        self.eventTap = eventTap

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0)
        if let runLoopSource = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
            print("[TextReplacementService] ✅ Added to run loop")
        }

        CGEvent.tapEnable(tap: eventTap, enable: true)
        print("[TextReplacementService] ✅ Key monitor setup complete")

        // Start timer to check if event tap is still enabled
        startEventTapCheckTimer()
    }

    private func startEventTapCheckTimer() {
        // Ensure timer operations happen on main thread
        let setupTimer = { [weak self] in
            self?.eventTapCheckTimer?.invalidate()
            self?.eventTapCheckTimer = nil

            // Check frequently to minimize dead time when tap is disabled (3s max gap)
            self?.eventTapCheckTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
                self?.checkAndReenableEventTap()

                // Periodically clear accumulated monitoring data
                if let self = self {
                    os_unfair_lock_lock(&self.callbackTimesLock)
                    if self.callbackExecutionTimes.count > self.maxExecutionTimesCount / 2 {
                        self.callbackExecutionTimes.removeAll(keepingCapacity: true)
                        os_unfair_lock_unlock(&self.callbackTimesLock)
                        #if DEBUG
                        print("[TextReplacementService] 🧹 Cleared callback execution times")
                        #endif
                    } else {
                        os_unfair_lock_unlock(&self.callbackTimesLock)
                    }
                }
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

    private func checkAndReenableEventTap() {
        guard let eventTap = eventTap else { return }

        let isEnabled = CGEvent.tapIsEnabled(tap: eventTap)

        // Only log if there's an issue
        if !isEnabled || eventTapDisabledCount > 0 {
            print("[TextReplacementService] 🔍 Periodic check - Tap enabled: \(isEnabled), Disabled count: \(eventTapDisabledCount)")

            if let lastDisabled = lastDisabledTime {
                print("[TextReplacementService] 📊 Last disabled: \(lastDisabled.timeIntervalSinceNow * -1)s ago")
            }
        }

        if !isEnabled {
            resetInputBuffer()
            print("[TextReplacementService] 🔴 Event tap found disabled in periodic check!")
            CGEvent.tapEnable(tap: eventTap, enable: true)

            // If re-enabling fails multiple times, recreate the event tap with exponential backoff
            if !CGEvent.tapIsEnabled(tap: eventTap) {
                eventTapDisabledCount += 1

                if eventTapDisabledCount > 3 {
                    print("[TextReplacementService] ❌ Event tap failed \(eventTapDisabledCount) times, recreating with backoff...")
                    let backoffDelay = min(Double(eventTapDisabledCount) * 0.5, 5.0) // Max 5 second delay

                    stopMonitoring()
                    DispatchQueue.main.asyncAfter(deadline: .now() + backoffDelay) { [weak self] in
                        self?.eventTapDisabledCount = 0 // Reset counter after recreation
                        self?.startMonitoring()
                    }
                } else {
                    print("[TextReplacementService] ⚠️ Failed to re-enable tap (attempt \(eventTapDisabledCount))")
                }
            } else {
                print("[TextReplacementService] ✅ Event tap re-enabled successfully")
                // Reset counter on successful re-enable
                if eventTapDisabledCount > 0 {
                    eventTapDisabledCount = 0
                }
            }
        } else {
            // Reset counter if tap is working fine
            if eventTapDisabledCount > 0 {
                eventTapDisabledCount = 0
            }
        }
    }

    // MARK: - Input boundaries

    /// Called when the active app or the current expansion policy changes.
    func resetInputBuffer() {
        clearInput()
        ExpansionUndo.shared.invalidate()
    }

    private func clearInput(cancelPending: Bool = true) {
        bufferLock.lock()
        inputBuffer.reset()
        if cancelPending { inputRevision &+= 1 }
        bufferLock.unlock()
    }

    /// Return true only when the clipboard coordinator has accepted a physical paste for replay.
    private func handleKeyDown(_ event: CGEvent) -> Bool {
        guard !ClipboardPasteCoordinator.isSynthetic(event) else { return false }
        let keyCode = CGKeyCode(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let modifiers = flags.intersection([.maskCommand, .maskControl, .maskShift, .maskAlternate, .maskSecondaryFn])
        if keyCode == kVK_Escape && modifiers.isEmpty {
            ExpansionUndo.shared.undoIfPossible()
        } else {
            ExpansionUndo.shared.invalidate()
        }

        // Defer before checking policy: the lease must protect the user's clipboard even if they
        // switch apps or pause expansion during a paste. A deferred Cmd+V hasn't moved the caret.
        if keyCode == kVK_ANSI_V, modifiers == .maskCommand {
            let revision = currentRevision
            let target = ExpansionTarget.capture()?.withInputGuard { self.currentRevision == revision }
            if ClipboardPasteCoordinator.shared.deferPhysicalPasteIfNeeded(at: target) {
                clearInput(cancelPending: false)
                return true
            }
        }

        guard ExpansionPreferences.shared.allowsTyping,
              !InputBuffer.isBoundary(keyCode: keyCode, flags: flags) else {
            clearInput()
            return false
        }

        let characters = keyCode == kVK_Delete ? "" : translatedCharacters(from: event, keyCode: keyCode)
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let now = CFAbsoluteTimeGetCurrent()
        bufferLock.lock()
        if phase != .idle {
            // Stop backspacing immediately if a new character arrives. After deletion, a printable
            // key must not silently discard the paste that replaces the now-missing command.
            // Another process's events are not the user typing: an input method re-posting one of
            // our backspaces would otherwise cancel the paste after the command is already gone.
            if ClipboardPasteCoordinator.isPostedByAnotherProcess(event) {
                bufferLock.unlock()
                return false
            }
            if InputBuffer.isBackspace(keyCode: keyCode, characters: characters)
                || (phase == .deleting && !inputBuffer.isDuplicate(
                    keyCode: keyCode, characters: characters, isAutorepeat: isAutorepeat, at: now
                )) {
                inputRevision &+= 1
            }
            bufferLock.unlock()
            return false
        }
        inputRevision &+= 1
        guard inputBuffer.record(keyCode: keyCode, characters: characters, isAutorepeat: isAutorepeat, at: now),
              let snippet = matcher.longestSuffixMatch(in: inputBuffer.text) else {
            bufferLock.unlock()
            return false
        }
        let revision = inputRevision
        bufferLock.unlock()

        // Probe the frontmost app only after a match. Secure input, games, and policy changes must
        // be rejected before deleting anything. An active Vietnamese IME alone isn't composition.
        guard let target = ExpansionTarget.capture(),
              ExpansionPreferences.shared.allowsTyping(in: target.application) else {
            clearInput()
            return false
        }
        let category = EdgeCaseHandler.detectAppCategory()
        guard !category.shouldDisableExpansion,
              beginExpansion(at: revision, typed: true) else {
            clearInput()
            return false
        }

        DispatchQueue.global(qos: .userInteractive).async {
            self.expand(snippet, target: target, category: category, typed: true, revision: revision)
        }
        return false
    }

    private func translatedCharacters(from event: CGEvent, keyCode: CGKeyCode) -> String {
        // Prefer the input method's text (e.g. evkey), with a layout fallback for raw events.
        if let characters = NSEvent(cgEvent: event)?.characters, !characters.isEmpty {
            return characters
        }
        guard let keyboard = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let layoutData = TISGetInputSourceProperty(keyboard, kTISPropertyUnicodeKeyLayoutData) else {
            return ""
        }
        let data = Unmanaged<CFData>.fromOpaque(layoutData).takeUnretainedValue()
        let layout = unsafeBitCast(CFDataGetBytePtr(data), to: UnsafePointer<UCKeyboardLayout>.self)
        var chars: [UniChar] = [0]
        var length = 0
        let status = UCKeyTranslate(
            layout, keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, 1, &length, &chars
        )
        guard status == noErr, length > 0 else { return "" }
        return String(decoding: chars.prefix(length), as: UTF16.self)
    }

    // MARK: - Expansion lifecycle

    private func beginExpansion(at revision: UInt64, typed: Bool) -> Bool {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        guard phase == .idle, inputRevision == revision else { return false }
        phase = typed ? .deleting : .inserting
        if !typed { inputBuffer.reset() }
        return true
    }

    private func endExpansion() {
        bufferLock.lock()
        inputBuffer.reset()
        phase = .idle
        bufferLock.unlock()
    }

    private var currentRevision: UInt64 {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        return inputRevision
    }

    private func guardedTarget(_ target: ExpansionTarget, typed: Bool, revision: UInt64) -> ExpansionTarget {
        target.addingInputGuard {
            self.currentRevision == revision && (!typed || ExpansionPreferences.shared.allowsTyping)
        }
    }

    func insertSnippetDirectly(_ snippet: Snippet, target: ExpansionTarget) {
        let revision = currentRevision
        guard target.isCurrent, beginExpansion(at: revision, typed: false) else { return }
        let category = EdgeCaseHandler.detectAppCategory()
        DispatchQueue.global(qos: .userInteractive).async {
            self.expand(snippet, target: target, category: category, typed: false, revision: revision)
        }
    }

    private func expand(
        _ snippet: Snippet, target: ExpansionTarget, category: EdgeCaseHandler.AppCategory,
        typed: Bool, revision: UInt64
    ) {
        let destination = guardedTarget(target, typed: typed, revision: revision)
        if MetafieldService.shared.containsMetafields(snippet.content) {
            // Never send backspaces after a panel has taken focus and the caret may have moved.
            if typed && !deleteLastCharacters(count: snippet.command.count, category: category, target: destination) {
                endExpansion()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (typed ? 0.1 : 0)) {
                guard destination.isCurrent else {
                    self.endExpansion()
                    return
                }
                let controller = MetafieldInputController.shared
                controller.showInputDialog(for: snippet, target: target) { content, values in
                    let revision = self.currentRevision
                    guard let content, target.isCurrent,
                          !typed || ExpansionPreferences.shared.allowsTyping(in: target.application) else {
                        self.endExpansion()
                        return
                    }
                    // The dialog temporarily owned focus. Keep the original PID and start a fresh
                    // input watch only after returning to it. Never recapture the frontmost app.
                    let restored = self.guardedTarget(target, typed: typed, revision: revision)
                    self.scheduleInsertion(
                        snippet, content: content, values: values ?? [:], target: restored, category: category,
                        replaceTrigger: false
                    )
                }
            }
        } else {
            let content = typed || snippet.hasRichContent
                ? snippet.content
                : processSnippetWithPlaceholders(snippet.content)
            scheduleInsertion(
                snippet, content: content, values: [:], target: destination, category: category,
                replaceTrigger: typed
            )
        }
    }

    private func scheduleInsertion(
        _ snippet: Snippet, content: String, values: [String: String], target: ExpansionTarget,
        category: EdgeCaseHandler.AppCategory, replaceTrigger: Bool
    ) {
        // beginLease can block on a previous clipboard restore. Never wait on the main queue.
        DispatchQueue.global(qos: .userInteractive).async {
            guard target.isCurrent else {
                self.endExpansion()
                return
            }
            if snippet.hasRichContent {
                RichContentService.shared.insertRichContent(
                    for: snippet, target: target, metafieldValues: values,
                    beforeFirstPaste: {
                        !replaceTrigger || self.deleteLastCharacters(
                            count: snippet.command.count, category: category, target: target
                        )
                    }
                ) { pasted in
                    if pasted { UsageTracker.shared.recordUsage(for: snippet.command) }
                    self.endExpansion()
                }
            } else {
                self.insertText(
                    content, command: snippet.command, target: target, category: category, replaceTrigger: replaceTrigger
                )
            }
        }
    }

    private func deleteLastCharacters(
        count: Int, category: EdgeCaseHandler.AppCategory, target: ExpansionTarget
    ) -> Bool {
        let source = cachedEventSource ?? CGEventSource(stateID: .hidSystemState)
        guard count > 0,
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: false) else {
            return false
        }
        [down, up].forEach {
            $0.flags = .maskNonCoalesced
            ClipboardPasteCoordinator.markAsSynthetic($0)
        }

        // Shift+Left emits escape sequences in terminals. Always delete with backspace.
        let delay = category.deletionDelay * (category.useSimpleDeletion || count <= 3 ? 1 : 0.6)
        for _ in 0..<count {
            guard target.isCurrent else { return false }
            down.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: delay)
            up.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: delay)
        }
        bufferLock.lock()
        inputBuffer.reset()
        phase = .inserting
        bufferLock.unlock()
        return true
    }

    // MARK: - Plain text paste

    private func insertText(
        _ text: String, command: String, target: ExpansionTarget,
        category: EdgeCaseHandler.AppCategory, replaceTrigger: Bool
    ) {
        guard !text.isEmpty else {
            endExpansion()
            return
        }
        let coordinator = ClipboardPasteCoordinator.shared
        let lease = coordinator.beginLease()
        var pasted = false
        defer {
            if !pasted {
                coordinator.restoreNow(lease)
                endExpansion()
            }
        }

        // Resolve from the lease's user-owned clipboard, never another expansion's temporary write.
        var cursorPosition: Int?
        let processedText = processSpecialKeywordsWithCursor(
            text, cursorPosition: &cursorPosition, clipboardSnapshot: .some(lease.originalClipboardString)
        )
        let pasteboard = NSPasteboard.general
        guard target.isCurrent, pasteboard.changeCount == lease.initialChangeCount else { return }
        pasteboard.clearContents()
        let didWrite = pasteboard.setString(processedText, forType: .string)
        let changeCount = pasteboard.changeCount
        coordinator.recordWrite(changeCount: changeCount, for: lease)

        guard didWrite, Self.settlePasteboardWrite(category: category, ourChangeCount: changeCount),
              pasteboard.string(forType: .string) == processedText, target.isCurrent else { return }

        // Waiting for a prior lease and preparing the clipboard can take hundreds of milliseconds.
        // Leave the command intact until the paste is ready and its target is still current.
        if replaceTrigger && !deleteLastCharacters(count: command.count, category: category, target: target) {
            return
        }
        let undo = replaceTrigger && cursorPosition == nil
            ? ExpansionUndo.shared.prepare(
                command: command, replacement: processedText, target: target
            )
            : nil
        guard ClipboardPasteCoordinator.postSyntheticPaste(interEventDelay: category.pasteDelay, while: {
            pasteboard.changeCount == changeCount && target.isCurrent
        }) else { return }
        pasted = true
        if category == .discord { usleep(5000) }
        undo?()
        UsageTracker.shared.recordUsage(for: command)

        // Resume typing before the delayed restore so fast, consecutive commands can start.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            self.endExpansion()
        }

        let slow = category == .discord || category == .virtualMachine || category == .remoteDesktop
        let restoreDelay: TimeInterval = slow ? 0.6 : 0.5
        let cursorDelay: TimeInterval
        switch category {
        case .discord, .virtualMachine, .remoteDesktop: cursorDelay = 0.4
        case .browser, .electronApp, .terminal: cursorDelay = 0.08
        default: cursorDelay = 0.05
        }
        let restoreClipboard = {
            DispatchQueue.main.asyncAfter(deadline: .now() + restoreDelay) {
                coordinator.restoreIfCurrent(lease)
            }
        }
        if let position = cursorPosition {
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + cursorDelay) {
                self.positionCursor(position: position, textLength: processedText.count, target: target)
                restoreClipboard()
            }
        } else {
            restoreClipboard()
        }
    }

    private func positionCursor(position: Int, textLength: Int, target: ExpansionTarget) {
        guard position >= 0, position < textLength,
              let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: 0x7B, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0x7B, keyDown: false) else { return }

        [down, up].forEach {
            $0.flags = .maskNonCoalesced
            ClipboardPasteCoordinator.markAsSynthetic($0)
        }
        for index in 0..<(textLength - position) {
            guard target.isCurrent else { return }
            down.post(tap: .cghidEventTap)
            usleep(400)
            up.post(tap: .cghidEventTap)
            usleep(400)
            if index % 10 == 9 { usleep(1000) }
        }
    }

    // MARK: - Dynamic keywords
    private func processSpecialKeywordsWithCursor(
        _ text: String,
        cursorPosition: inout Int?,
        clipboardSnapshot: String?? = nil
    ) -> String {
        var processedText = text

        // Check if text contains any special keywords
        if !text.contains("{") || !text.contains("}") {
            return text
        }

        // Use cached regex
        guard let regex = TextReplacementService.keywordRegex else {
            return text
        }

        // Find all matches
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: text.utf16.count))

        // Process matches in reverse order to avoid range issues
        for match in matches.reversed() {
            guard let range = Range(match.range, in: processedText) else { continue }
            let keyword = String(processedText[range])
            let keywordStartPos = processedText.distance(from: processedText.startIndex, to: range.lowerBound)
            let keywordLength = keyword.count

            // Get the keyword without braces
            let cleanKeyword = String(keyword.dropFirst().dropLast())

            // Skip cursor keyword as it's handled separately
            if cleanKeyword == "cursor" {
                // Store cursor position and remove the {cursor} marker
                cursorPosition = keywordStartPos
                processedText = processedText.replacingOccurrences(of: keyword, with: "", range: range)
                continue
            }

            // Replace with appropriate value based on keyword
            let replacement = processKeyword(cleanKeyword, clipboardSnapshot: clipboardSnapshot)

            // Check if this replacement affects cursor position
            if let currentCursorPos = cursorPosition, keywordStartPos <= currentCursorPos {
                cursorPosition = currentCursorPos + replacement.count - keywordLength
            }

            // Replace in the text
            processedText = processedText.replacingOccurrences(of: keyword, with: replacement, range: range)
        }

        return processedText
    }

    // Helper function to process individual keywords
    private func processKeyword(_ keyword: String, clipboardSnapshot: String?? = nil) -> String {
        let lowercased = keyword.lowercased()
        let clipboardContent: String
        if let capturedSnapshot = clipboardSnapshot {
            clipboardContent = capturedSnapshot ?? ""
        } else {
            clipboardContent = NSPasteboard.general.string(forType: .string) ?? ""
        }

        // Handle random with custom range: {random:min-max}
        if lowercased.hasPrefix("random:") {
            let rangeStr = String(lowercased.dropFirst(7)) // Remove "random:"
            let parts = rangeStr.split(separator: "-")
            if parts.count == 2,
               let min = Int(parts[0]),
               let max = Int(parts[1]),
               min < max {
                return "\(Int.random(in: min...max))"
            }
            return "\(Int.random(in: 1...100))" // Default range
        }

        switch lowercased {
        case "clipboard":
            return clipboardContent
        case "random-number":
            return "\(Int.random(in: 1...1000))"
        case "dd/mm":
            return TextReplacementService.dateFormatterDDMM.string(from: Date())
        case "dd/mm/yyyy":
            return TextReplacementService.dateFormatterDDMMYYYY.string(from: Date())
        case "time":
            return TextReplacementService.timeFormatter.string(from: Date())
        case "time:short":
            return TextReplacementService.timeFormatterShort.string(from: Date())
        case "yyyy-mm-dd":
            return TextReplacementService.dateFormatterISO.string(from: Date())
        case "mm/dd/yyyy":
            return TextReplacementService.dateFormatterUS.string(from: Date())
        case "weekday":
            return TextReplacementService.weekdayFormatter.string(from: Date())
        case "month":
            return TextReplacementService.monthFormatter.string(from: Date())
        case "datetime":
            return TextReplacementService.dateTimeFormatter.string(from: Date())
        case "date-iso":
            return TextReplacementService.iso8601Formatter.string(from: Date())
        case "uuid":
            return UUID().uuidString
        case "timestamp":
            return "\(Int(Date().timeIntervalSince1970))"
        case "upper":
            return clipboardContent.uppercased()
        case "lower":
            return clipboardContent.lowercased()
        default:
            return "{\(keyword)}"
        }
    }

    // Keyword-only processing (no {cursor} handling). Exposed so rich-content text
    // blocks can resolve dynamic keywords ({time}, {uuid}, …) on the paste path.
    func processSpecialKeywords(_ text: String) -> String {
        var dummyCursorPos: Int? = nil
        return processSpecialKeywordsWithCursor(text, cursorPosition: &dummyCursorPos)
    }

    func processSpecialKeywords(_ text: String, clipboardSnapshot: String?) -> String {
        var dummyCursorPos: Int? = nil
        return processSpecialKeywordsWithCursor(
            text,
            cursorPosition: &dummyCursorPos,
            clipboardSnapshot: .some(clipboardSnapshot)
        )
    }

    /// Disable App Nap for as long as we monitor keystrokes. The user-initiated tier keeps
    /// the app at full QoS (no timer coalescing, XPC connections stay warm) so pasteboard
    /// writes propagate before the synthesized Cmd+V fires. Idempotent — safe to call repeatedly.
    ///
    /// `.userInitiatedAllowingIdleSystemSleep`, not `.userInitiated`: the latter bundles
    /// `idleSystemSleepDisabled`, which shows up in `pmset -g assertions` as
    /// PreventUserIdleSystemSleep and, held for the app's whole lifetime, stops the Mac from
    /// ever sleeping on its own. Staying un-napped needs none of that.
    private func beginActivityAssertion() {
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Real-time snippet expansion requires timely pasteboard access"
        )
    }

    private func endActivityAssertion() {
        if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    func startMonitoring() {
        guard !isMonitoring else {
            print("[TextReplacementService] Already monitoring")
            return
        }

        isMonitoring = true
        resetInputBuffer()
        beginActivityAssertion()
        setupKeyMonitor()
        print("[TextReplacementService] Started monitoring")
    }

    func stopMonitoring() {
        isMonitoring = false
        endActivityAssertion()

        // Capture timer reference
        let eventTapTimer = eventTapCheckTimer

        // Clear our reference
        eventTapCheckTimer = nil

        // Invalidate timer on main thread without blocking
        let invalidateTimers = {
            eventTapTimer?.invalidate()
        }

        if Thread.isMainThread {
            invalidateTimers()
        } else {
            DispatchQueue.main.async {
                invalidateTimers()
            }
        }

        if let eventTap = eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }

        if let runLoopSource = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        }

        // Properly release the retain cycle
        if let selfRef = selfReference {
            selfRef.release()
            selfReference = nil
        }

        eventTap = nil
        runLoopSource = nil
        resetInputBuffer()

        // Clear accumulated monitoring data
        callbackExecutionTimes.removeAll()
        eventTapDisabledCount = 0
        lastDisabledTime = nil

        print("[TextReplacementService] Stopped monitoring and cleaned up resources")
    }

    func updateSnippets(_ snippets: [Snippet]) {
        snippetQueue.async {
            let next = CommandMatcher(snippets)
            self.bufferLock.lock()
            let previous = self.matcher
            self.matcher = next
            self.bufferLock.unlock()
            // Releasing a large trie can be expensive. Keep destruction outside the tap's lock.
            withExtendedLifetime(previous) {}
        }
    }

    func replaceText(in text: String) -> String {
        var result = text
        let snippets = snippetQueue.sync { matcher.longestFirst }
        for snippet in snippets where result.contains(snippet.command) {
            let processedContent = processSpecialKeywords(snippet.content)
            result = result.replacingOccurrences(of: snippet.command, with: processedContent)
            UsageTracker.shared.recordUsage(for: snippet.command)
        }
        return result
    }

    func containsCommand(_ text: String) -> Bool {
        snippetQueue.sync { matcher.longestSuffixMatch(in: text) != nil }
    }

    func getContentForCommand(_ command: String) -> String? {
        let content = snippetQueue.sync { matcher.contentByCommand[command] }
        return content.map { processSpecialKeywords($0) }
    }

    func processTextInput(_ text: String) -> String? {
        guard let snippet = snippetQueue.sync(execute: { matcher.longestSuffixMatch(in: text) }) else {
            return nil
        }
        return String(text.dropLast(snippet.command.count)) + processSpecialKeywords(snippet.content)
    }

    // Process snippet content with interactive placeholder handling
    private func processSnippetWithPlaceholders(_ content: String) -> String {
        // Check if content has placeholders in the format [[placeholder:default]]
        let placeholderPattern = "\\[\\[([^:]+):([^\\]]+)\\]\\]"
        guard let regex = try? NSRegularExpression(pattern: placeholderPattern, options: []) else {
            return content
        }

        let matches = regex.matches(in: content, options: [], range: NSRange(location: 0, length: content.utf16.count))

        if matches.isEmpty {
            return content
        }

        // Collect all placeholders
        var placeholders: [(name: String, defaultValue: String, range: NSRange)] = []
        for match in matches {
            if let nameRange = Range(match.range(at: 1), in: content),
               let defaultRange = Range(match.range(at: 2), in: content) {
                let name = String(content[nameRange])
                let defaultValue = String(content[defaultRange])
                placeholders.append((name: name, defaultValue: defaultValue, range: match.range))
            }
        }

        // For now, replace with default values
        // In future, we can show a dialog to get user input
        var result = content
        for placeholder in placeholders.reversed() {
            if let range = Range(placeholder.range, in: result) {
                result = result.replacingCharacters(in: range, with: placeholder.defaultValue)
            }
        }

        // Dynamic keywords are resolved later by insertText from the lease's original clipboard snapshot.
        return result
    }
}

// MARK: - Shared pasteboard settle guard

extension TextReplacementService {
    /// Sleep briefly (category-aware) so the pasteboard-server write propagates cross-process before
    /// a synthesized Cmd+V fires, then verify nothing else raced our write in the meantime. Shared by
    /// every paste path (plain-text and rich content). Our writes bump changeCount locally before
    /// the server flushes, so polling changeCount alone cannot signal cross-process propagation.
    /// Returns false if the pasteboard no longer holds our write (caller should abort + restore).
    static func settlePasteboardWrite(category: EdgeCaseHandler.AppCategory, ourChangeCount: Int) -> Bool {
        let delay: TimeInterval = (category == .discord || category == .virtualMachine || category == .remoteDesktop) ? 0.045 : 0.025
        Thread.sleep(forTimeInterval: delay)
        return NSPasteboard.general.changeCount == ourChangeCount
    }
}
