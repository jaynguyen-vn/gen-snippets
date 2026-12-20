import Combine
import Foundation

/// The list, keyboard navigation and insertion all use the same filtered results.
final class SnippetRanking: ObservableObject {
    enum Group: String, CaseIterable {
        case favorites = "Favorites"
        case recent = "Recent"
        case other = "Other Snippets"
    }

    struct Section: Identifiable {
        let id: Group
        let snippets: [Snippet]
    }

    @Published var query = "" {
        didSet {
            if query != oldValue { filter(keeping: nil) }
        }
    }
    @Published private(set) var sections: [Section] = []
    @Published private(set) var selectedIndex: Int?
    private(set) var results: [Snippet] = []

    var selectedSnippet: Snippet? {
        guard let index = selectedIndex, results.indices.contains(index) else { return nil }
        return results[index]
    }

    private let defaults: UserDefaults
    private static let favoritesKey = "quickSearchFavoriteIDs"
    private var favoriteIDs: Set<String>
    private var snippets: [Snippet]
    private var recentCommands: [String]
    private var orderedSections: [Section] = []

    init(snippets: [Snippet], recentCommands: [String], defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.favoriteIDs = Set(defaults.stringArray(forKey: Self.favoritesKey) ?? [])
        self.snippets = snippets
        self.recentCommands = recentCommands
        rank()
    }

    func updateSnippets(_ snippets: [Snippet]) {
        self.snippets = snippets
        rank()
    }

    func updateRecentCommands(_ commands: [String]) {
        guard commands != recentCommands else { return }
        recentCommands = commands
        rank()
    }

    func toggleFavorite(_ id: String) {
        if !favoriteIDs.insert(id).inserted {
            favoriteIDs.remove(id)
        }
        defaults.set(favoriteIDs.sorted(), forKey: Self.favoritesKey)
        rank()
    }

    func select(_ id: String) {
        if let index = results.firstIndex(where: { $0.id == id }) {
            selectedIndex = index
        }
    }

    func move(by offset: Int) {
        guard let index = selectedIndex else { return }
        selectedIndex = min(max(0, index + offset), results.count - 1)
    }

    private func rank() {
        // UsageTracker keys history by command and returns it newest first. A renamed
        // snippet keeps its star by ID, while its history follows the current command.
        let recentCommandSet = Set(recentCommands)
        let snippetsByGroup = Dictionary(grouping: snippets) { snippet -> Group in
            if favoriteIDs.contains(snippet.id) { return .favorites }
            return recentCommandSet.contains(snippet.command) ? .recent : .other
        }
        orderedSections = Group.allCases.compactMap { group in
            guard let groupSnippets = snippetsByGroup[group] else { return nil }
            guard group == .recent else { return Section(id: group, snippets: groupSnippets) }
            let snippetsByCommand = Dictionary(grouping: groupSnippets, by: \.command)
            let recentSnippets = recentCommands.flatMap { snippetsByCommand[$0] ?? [] }
            return Section(id: group, snippets: recentSnippets)
        }
        filter(keeping: selectedSnippet?.id)
    }

    private func filter(keeping selectedID: String?) {
        sections = orderedSections.compactMap { section in
            guard !query.isEmpty else { return section }
            let matches = section.snippets.filter { snippet in
                snippet.command.localizedCaseInsensitiveContains(query) ||
                (snippet.description ?? "").localizedCaseInsensitiveContains(query) ||
                snippet.content.localizedCaseInsensitiveContains(query)
            }
            return matches.isEmpty ? nil : Section(id: section.id, snippets: matches)
        }
        results = sections.flatMap(\.snippets)
        selectedIndex = results.firstIndex { $0.id == selectedID } ?? results.indices.first
    }
}
