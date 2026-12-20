import Carbon
import CoreGraphics
import Foundation

/// Value state owned by the event tap. The caller serializes updates with resets from the UI.
struct InputBuffer {
  private static let capacity = CommandValidation.lengthRange.upperBound
  private static let timeout: TimeInterval = 15
  private static let printable = CharacterSet.whitespaces.union(.alphanumerics).union(.punctuationCharacters)

  private(set) var text = ""
  private var lastActivity: TimeInterval?
  private var lastKey: (code: CGKeyCode, time: TimeInterval)?
  private var lastInput: (characters: String, time: TimeInterval)?

  mutating func reset() {
    self = InputBuffer()
  }

  /// A shortcut, caret move or selection change breaks the correspondence with on-screen text.
  static func isBoundary(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
    if flags.contains(.maskCommand) || flags.contains(.maskControl) { return true }
    switch Int(keyCode) {
    case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
         kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete,
         kVK_Return, kVK_ANSI_KeypadEnter, kVK_Tab, kVK_Escape:
      return true
    case kVK_Delete:
      return flags.contains(.maskAlternate) || flags.contains(.maskSecondaryFn)
    default:
      return false
    }
  }

  static func isBackspace(keyCode: CGKeyCode, characters: String) -> Bool {
    keyCode == kVK_Delete || characters.utf16.contains(0x7F) || characters.utf16.contains(0x08)
  }

  /// OpenKey/evkey may deliver the final key twice, including while deletion has already begun.
  /// Genuine macOS key repeats must pass both filters.
  func isDuplicate(keyCode: CGKeyCode, characters: String, isAutorepeat: Bool, at now: TimeInterval) -> Bool {
    guard !isAutorepeat else { return false }
    if let lastKey, keyCode == lastKey.code, now - lastKey.time < 0.008 { return true }
    if let lastInput, characters == lastInput.characters, now - lastInput.time <= 0.03 { return true }
    return false
  }

  /// Returns true when the caller should look for a suffix, including after a genuine backspace.
  mutating func record(
    keyCode: CGKeyCode,
    characters: String,
    isAutorepeat: Bool = false,
    at now: TimeInterval
  ) -> Bool {
    if let lastActivity, now < lastActivity || now - lastActivity >= Self.timeout {
      reset()
    }

    if Self.isBackspace(keyCode: keyCode, characters: characters) {
      lastActivity = now
      lastKey = nil
      lastInput = nil
      guard !text.isEmpty else { return false }
      text.removeLast()
      // Recover a command exposed by correcting a typo, e.g. ";sigx" + Backspace.
      return text.count >= CommandValidation.lengthRange.lowerBound
    }

    if isDuplicate(keyCode: keyCode, characters: characters, isAutorepeat: isAutorepeat, at: now) {
      return false
    }
    lastKey = (keyCode, now)

    guard !characters.isEmpty else { return false }
    guard characters.rangeOfCharacter(from: Self.printable) != nil else {
      reset()
      return false
    }

    lastInput = (characters, now)
    lastActivity = now
    text += characters
    let overflow = text.count - Self.capacity
    if overflow > 0 { text.removeFirst(overflow) }
    return text.count >= CommandValidation.lengthRange.lowerBound
  }
}
