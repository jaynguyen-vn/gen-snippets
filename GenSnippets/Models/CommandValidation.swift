import Foundation

struct CommandValidation {
  static let lengthRange = 2...50

  enum Issue: Equatable {
    case length
    case duplicate
    case prefix(shorter: String, longer: String)
  }

  let command: String
  let issue: Issue?
  let canSave: Bool

  init(_ input: String, in snippets: [Snippet], editing original: Snippet? = nil) {
    // Preserve existing triggers verbatim, including any intentional trailing space.
    let candidate = input == original?.command ? input : input.trimmingCharacters(in: .whitespacesAndNewlines)
    command = candidate
    let unchanged = candidate == original?.command

    guard Self.lengthRange.contains(candidate.count) else {
      issue = .length
      canSave = unchanged && !candidate.isEmpty
      return
    }

    // The matcher compares case-sensitive Characters and checks after each keystroke.
    // A later exact duplicate takes priority over an earlier prefix warning.
    var conflict: Issue?
    for snippet in snippets where snippet.id != original?.id && !snippet.command.isEmpty {
      let existing = snippet.command
      if existing == candidate {
        issue = .duplicate
        canSave = unchanged
        return
      }
      if conflict == nil {
        if candidate.hasPrefix(existing) {
          conflict = .prefix(shorter: existing, longer: candidate)
        } else if existing.hasPrefix(candidate) {
          conflict = .prefix(shorter: candidate, longer: existing)
        }
      }
    }
    issue = conflict
    canSave = true
  }
}
