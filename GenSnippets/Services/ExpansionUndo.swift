import AppKit
import ApplicationServices

/// AX uses UTF-16 offsets. Even canonically equivalent text may refer to a different edit.
struct ExpansionUndoEdit {
  let command: String
  let replacement: String
  let range: NSRange

  init?(command: String, replacement: String, insertion: NSRange) {
    let length = replacement.utf16.count
    guard !command.isEmpty, length > 0, insertion.length == 0,
          insertion.location >= 0, insertion.location < NSNotFound - length else { return nil }
    self.command = command
    self.replacement = replacement
    range = NSRange(location: insertion.location, length: length)
  }

  var caret: NSRange { NSRange(location: NSMaxRange(range), length: 0) }

  func matches(_ text: String?) -> Bool {
    guard let text else { return false }
    return replacement.utf16.elementsEqual(text.utf16)
  }
}

/// A key or click can arrive before Cmd+V is posted or while AX is checking the edit.
/// Each transition retires the previous generation so neither operation can revive stale work.
struct ExpansionUndoState<Record> {
  private(set) var generation: UInt64 = 0
  private var pending: (record: Record, deadline: DispatchTime)?

  @discardableResult
  mutating func invalidate() -> UInt64 {
    pending = nil
    generation &+= 1
    return generation
  }

  mutating func arm(_ record: Record, for generation: UInt64, now: DispatchTime) -> DispatchTime? {
    guard self.generation == generation, pending == nil else { return nil }
    let deadline = now + .seconds(3)
    pending = (record, deadline)
    return deadline
  }

  mutating func take(now: DispatchTime) -> (record: Record, generation: UInt64, deadline: DispatchTime)? {
    let item = pending
    invalidate()
    guard let item, now < item.deadline else { return nil }
    return (item.record, generation, item.deadline)
  }
}

/// One-shot Escape undo for typed plain text. No Accessibility call runs under the event tap's lock.
final class ExpansionUndo {
  static let shared = ExpansionUndo()

  private struct Record {
    let field: UndoTextField
    let edit: ExpansionUndoEdit
  }

  private let lock = NSLock()
  private var state = ExpansionUndoState<Record>()
  private let queue = DispatchQueue(label: "GenSnippets.ExpansionUndo", qos: .userInitiated)

  private init() {}

  private func withState<T>(_ action: (inout ExpansionUndoState<Record>) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return action(&state)
  }

  func invalidate() {
    withState { _ = $0.invalidate() }
  }

  /// Capture the insertion point after trigger deletion. Only arm if the paste is actually posted.
  func prepare(command: String, replacement: String, target: ExpansionTarget) -> (() -> Void)? {
    let generation = withState { $0.invalidate() }
    guard target.isCurrent, let field = UndoTextField(application: target.application),
          let insertion = field.selection(),
          let edit = ExpansionUndoEdit(command: command, replacement: replacement, insertion: insertion) else {
      return nil
    }
    let record = Record(field: field, edit: edit)
    return { [self] in
      guard let deadline = withState({ $0.arm(record, for: generation, now: .now()) }) else { return }
      // Release the replacement even if the user never presses another key.
      queue.asyncAfter(deadline: deadline) { [self] in
        withState {
          if $0.generation == generation { $0.invalidate() }
        }
      }
    }
  }

  func undoIfPossible() {
    guard let item = withState({ $0.take(now: .now()) }) else { return }
    queue.async { [self] in
      // Once selection starts, let it finish or roll back even if the clock crosses the deadline.
      guard DispatchTime.now() < item.deadline else { return }
      item.record.field.restore(item.record.edit) {
        withState { $0.generation == item.generation }
      }
    }
  }
}

private struct UndoTextField {
  private let target: ExpansionTarget
  private let app: AXUIElement
  private let element: AXUIElement

  init?(application: NSRunningApplication) {
    // Escape itself resets the typing guard. Keep checking process identity and secure input.
    target = ExpansionTarget(application: application)
    let pid = application.processIdentifier
    app = AXUIElementCreateApplication(pid)
    var owner: pid_t = 0
    // Bound the two pre-paste requests per object without changing the global AX timeout.
    guard AXUIElementSetMessagingTimeout(app, 0.01) == .success,
          let focused = Self.focusedElement(in: app),
          AXUIElementGetPid(focused, &owner) == .success, owner == pid,
          AXUIElementSetMessagingTimeout(focused, 0.01) == .success else { return nil }
    element = focused
  }

  private static func focusedElement(in app: AXUIElement) -> AXUIElement? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
  }

  private var isFocused: Bool {
    guard target.isCurrent, let focused = Self.focusedElement(in: app) else { return false }
    return CFEqual(element, focused)
  }

  /// Get text-field metadata together, never the document's AXValue.
  func selection() -> NSRange? {
    let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXSelectedTextRangeAttribute,
                      kAXSelectedTextRangesAttribute]
    var result: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &result) == .success,
          let values = result as? [AnyObject], values.count == attributes.count,
          let role = values[0] as? String, role == kAXTextFieldRole || role == kAXTextAreaRole,
          let selected = Self.range(values[2]) else { return nil }
    if let subrole = values[1] as? String {
      guard subrole != kAXSecureTextFieldSubrole else { return nil }
    } else if !Self.isAbsent(values[1]) {
      return nil
    }
    if let ranges = values[3] as? [AnyObject] {
      guard ranges.count == 1, Self.range(ranges[0]) == selected else { return nil }
    } else if !Self.isAbsent(values[3]) {
      return nil
    }
    return selected
  }

  /// Optional AX attributes may be unsupported. Communication errors must still abort undo.
  private static func isAbsent(_ value: AnyObject) -> Bool {
    if value is NSNull { return true }
    var error = AXError.success
    guard CFGetTypeID(value) == AXValueGetTypeID(),
          AXValueGetValue(value as! AXValue, .axError, &error) else { return false }
    return error == .attributeUnsupported || error == .noValue
  }

  private static func range(_ value: AnyObject) -> NSRange? {
    var range = CFRange()
    guard CFGetTypeID(value) == AXValueGetTypeID(),
          AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
    return NSRange(location: range.location, length: range.length)
  }

  private func canSet(_ attribute: String) -> Bool {
    var writable = DarwinBoolean(false)
    return AXUIElementIsAttributeSettable(element, attribute as CFString, &writable) == .success
      && writable.boolValue
  }

  private func select(_ range: NSRange) -> Bool {
    var selection = CFRange(location: range.location, length: range.length)
    guard let value = AXValueCreate(.cfRange, &selection) else { return false }
    return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
  }

  func restore(_ edit: ExpansionUndoEdit, isValid: () -> Bool) {
    var range = CFRange(location: edit.range.location, length: edit.range.length)
    var text: CFTypeRef?
    // Prove what is at the original location before changing even the selection.
    guard isValid(), isFocused, selection() == edit.caret,
          canSet(kAXSelectedTextRangeAttribute), canSet(kAXSelectedTextAttribute),
          let parameter = AXValueCreate(.cfRange, &range),
          AXUIElementCopyParameterizedAttributeValue(
            element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &text
          ) == .success, edit.matches(text as? String),
          isFocused, selection() == edit.caret, isValid(), select(edit.range) else { return }

    var selectedText: CFTypeRef?
    guard isValid(), isFocused, selection() == edit.range,
          AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedText) == .success,
          edit.matches(selectedText as? String), isFocused, selection() == edit.range, isValid(),
          AXUIElementSetAttributeValue(
            element, kAXSelectedTextAttribute as CFString, edit.command as CFString
          ) == .success else {
      // Do not disturb a new user selection if the field stopped accepting edits.
      if isFocused, selection() == edit.range { _ = select(edit.caret) }
      return
    }
  }
}
