import Foundation

/// Built off the event tap and published as one immutable snapshot. Reversing the commands
/// makes the deepest match the longest suffix, independent of the number of snippets.
final class CommandMatcher {
  private final class Node {
    var children: [Character: Node] = [:]
    var snippet: Snippet?
  }

  private let root = Node()
  let longestFirst: [Snippet]
  let contentByCommand: [String: String]

  init(_ snippets: [Snippet] = []) {
    longestFirst = snippets.sorted { $0.command.count > $1.command.count }
    var lookup = [String: String]()
    for snippet in snippets where !snippet.command.isEmpty {
      lookup[snippet.command] = snippet.content
      var node = root
      for character in snippet.command.reversed() {
        if let child = node.children[character] {
          node = child
        } else {
          let child = Node()
          node.children[character] = child
          node = child
        }
      }
      node.snippet = snippet
    }
    contentByCommand = lookup
  }

  func longestSuffixMatch(in buffer: String) -> Snippet? {
    var node = root
    var best: Snippet?
    for character in buffer.reversed() {
      guard let child = node.children[character] else { break }
      node = child
      if let snippet = node.snippet {
        best = snippet
      }
    }
    return best
  }
}
