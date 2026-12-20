import Foundation

/// The serial queue owns the cache, the delayed write and the revision used by restore.
final class LocalStorageService {
    static let shared = LocalStorageService(
        defaults: .standard, directory: RichContentService.shared.richContentDirectory
    )

    private let categoriesKey = "localCategories"
    private let snippetsKey = "localSnippets"
    private let defaults: UserDefaults
    let attachments: PortableAttachments
    private let queue = DispatchQueue(label: "com.gensnippets.storage")
    private var categories: [Category] = []
    private var snippets: [Snippet] = []
    private var pendingSave: DispatchWorkItem?
    private var revision: UInt64 = 0
    private var loadedSuccessfully = true
    var isLibraryAvailable: Bool { queue.sync { loadedSuccessfully } }

    init(defaults: UserDefaults, directory: URL) {
        self.defaults = defaults
        attachments = PortableAttachments(directory: directory)
        do {
            if defaults.object(forKey: categoriesKey) != nil {
                guard let data = defaults.data(forKey: categoriesKey) else { throw BackupError.invalidLibrary }
                categories = try JSONDecoder().decode([Category].self, from: data)
            }
            if defaults.object(forKey: snippetsKey) != nil {
                guard let data = defaults.data(forKey: snippetsKey) else { throw BackupError.invalidLibrary }
                snippets = try JSONDecoder().decode([Snippet].self, from: data)
            }
            try Self.validate(categories: categories, snippets: snippets)
        } catch {
            // Never treat a damaged library as a successful empty load and sweep its files.
            snippets = []
            categories = []
            loadedSuccessfully = false
            print("[LocalStorage] Invalid library. Automatic writes and cleanup disabled.")
        }
    }

    func loadCategories() -> [Category] { queue.sync { categories } }
    func loadSnippets() -> [Snippet] { queue.sync { snippets } }

    func saveCategories(_ values: [Category]) {
        queue.sync {
            guard loadedSuccessfully else { return }
            categories = values
            scheduleSave()
        }
    }

    func createCategory(_ category: Category) -> Category? {
        queue.sync {
            guard loadedSuccessfully else { return nil }
            categories.append(category)
            scheduleSave()
            return category
        }
    }

    func updateCategory(_ id: String, _ category: Category) -> Category? {
        queue.sync {
            guard loadedSuccessfully, let index = categories.firstIndex(where: { $0.id == id }) else { return nil }
            categories[index] = category
            scheduleSave()
            return category
        }
    }

    func deleteCategory(_ id: String) -> Bool {
        queue.sync {
            guard loadedSuccessfully, let index = categories.firstIndex(where: { $0.id == id }) else {
                return false
            }
            categories.remove(at: index)
            for i in snippets.indices where snippets[i].categoryId == id {
                snippets[i].categoryId = nil
            }
            scheduleSave()
            return true
        }
    }

    func saveSnippets(_ values: [Snippet]) {
        queue.sync {
            guard loadedSuccessfully else { return }
            snippets = values
            scheduleSave()
        }
    }

    func createSnippet(_ snippet: Snippet) -> Snippet? {
        queue.sync {
            guard loadedSuccessfully else { return nil }
            snippets.append(snippet)
            scheduleSave()
            return snippet
        }
    }

    func updateSnippet(_ id: String, _ snippet: Snippet) -> Snippet? {
        queue.sync {
            guard loadedSuccessfully, let index = snippets.firstIndex(where: { $0.id == id }) else { return nil }
            snippets[index] = snippet
            scheduleSave()
            return snippet
        }
    }

    func deleteSnippet(_ id: String) -> Bool {
        queue.sync {
            guard loadedSuccessfully, let index = snippets.firstIndex(where: { $0.id == id }) else { return false }
            snippets.remove(at: index)
            scheduleSave()
            return true
        }
    }

    func clearAllData() {
        queue.sync {
            guard loadedSuccessfully else { return }
            pendingSave?.cancel()
            pendingSave = nil
            categories = []
            snippets = []
            revision &+= 1
            defaults.removeObject(forKey: categoriesKey)
            defaults.removeObject(forKey: snippetsKey)
        }
    }

    private func scheduleSave() {
        revision &+= 1
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flush() }
        pendingSave = work
        queue.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func flush() {
        guard pendingSave != nil, loadedSuccessfully else { return }
        do {
            try persist(categories: categories, snippets: snippets)
        } catch {
            print("[LocalStorage] Could not encode library: \(error)")
        }
    }

    private func persist(categories: [Category], snippets: [Snippet]) throws {
        let encodedCategories = try JSONEncoder().encode(categories)
        let encodedSnippets = try JSONEncoder().encode(snippets)
        defaults.set(encodedSnippets, forKey: snippetsKey)
        defaults.set(encodedCategories, forKey: categoriesKey)
        pendingSave?.cancel()
        pendingSave = nil
    }

    func forceSave() { queue.sync { flush() } }
    func generateId() -> String { UUID().uuidString }

    func snapshot() throws -> ExportData {
        try queue.sync {
            guard loadedSuccessfully else { throw BackupError.invalidLibrary }
            return ExportData(categories: categories, snippets: snippets, exportDate: Date(), version: "2.0")
        }
    }

    var currentRevision: UInt64 { queue.sync { revision } }

    /// Commit only after every attachment is available. Do not race an edit made during restore.
    func replaceLibrary(categories: [Category], snippets: [Snippet], expectedRevision: UInt64) throws {
        try queue.sync {
            guard revision == expectedRevision else { throw BackupError.libraryChanged }
            try persist(categories: categories, snippets: snippets)
            self.categories = categories
            self.snippets = snippets
            revision &+= 1
            loadedSuccessfully = true
        }
    }
}
