import Foundation

class ShareService {
    static let shared = ShareService(storage: .shared)

    private let storage: LocalStorageService

    init(storage: LocalStorageService) {
        self.storage = storage
    }

    // MARK: - Export

    /// Export a single category with all its snippets
    func exportCategory(_ category: Category) throws -> ShareExportData {
        let categorySnippets = try storage.snapshot().snippets.filter { $0.categoryId == category.id }

        let shareSnippets = try categorySnippets.map { snippet in
            try ShareSnippet(from: snippet, categoryName: category.name, attachments: storage.attachments)
        }

        return ShareExportData(
            categoryName: category.name,
            snippets: shareSnippets
        )
    }

    /// Export selected snippets by their IDs
    func exportSnippets(_ snippetIds: Set<String>) throws -> ShareExportData {
        let library = try storage.snapshot()

        // Build category lookup
        var categoryNameById: [String: String] = [:]
        for category in library.categories {
            categoryNameById[category.id] = category.name
        }

        let selectedSnippets = library.snippets.filter { snippetIds.contains($0.id) }

        let shareSnippets = try selectedSnippets.map { snippet in
            let categoryName = snippet.categoryId.flatMap { categoryNameById[$0] }
            return try ShareSnippet(from: snippet, categoryName: categoryName, attachments: storage.attachments)
        }

        // If all snippets are from the same category, include the category name
        let uniqueCategories = Set(shareSnippets.compactMap { $0.categoryName })
        let categoryName = uniqueCategories.count == 1 ? uniqueCategories.first : nil

        return ShareExportData(
            categoryName: categoryName,
            snippets: shareSnippets
        )
    }

    func writeToFile(_ data: ShareExportData, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        let jsonData = try encoder.encode(data)

        try jsonData.write(to: url, options: .atomic)
    }

    /// Generate a filename for export
    func generateExportFilename(categoryName: String?, snippetCount: Int) -> String {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HH-mm"
        let dateString = dateFormatter.string(from: Date())

        if let name = categoryName {
            let safeName = name.replacingOccurrences(of: " ", with: "_")
                .replacingOccurrences(of: "/", with: "-")
            return "GenSnippets_\(safeName)_\(dateString).json"
        } else {
            return "GenSnippets_\(snippetCount)_snippets_\(dateString).json"
        }
    }

    // MARK: - Import

    /// Parse a share file and return the data
    func parseShareFile(from url: URL) throws -> ShareExportData {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ShareExportData.self, from: data)
    }

    /// Detect conflicts between imported data and existing data
    func detectConflicts(in shareData: ShareExportData) -> [SnippetConflictInfo] {
        let existingSnippets = storage.loadSnippets()

        // Build command -> snippet lookup
        var existingByCommand: [String: Snippet] = [:]
        for snippet in existingSnippets {
            existingByCommand[snippet.command] = snippet
        }

        var conflicts: [SnippetConflictInfo] = []

        for shareSnippet in shareData.snippets {
            if let existingSnippet = existingByCommand[shareSnippet.command] {
                let suggestedRename = generateUniqueCommand(shareSnippet.command)
                conflicts.append(SnippetConflictInfo(
                    command: shareSnippet.command,
                    existingSnippet: existingSnippet,
                    incomingSnippet: shareSnippet,
                    suggestedRename: suggestedRename
                ))
            }
        }

        return conflicts
    }

    /// Inserting the copy number near the start avoids firing the original trigger first.
    func generateUniqueCommand(_ baseCommand: String) -> String {
        let existing = Set(storage.loadSnippets().map(\.command))
        var number = 2
        while true {
            let prefix = String(baseCommand.prefix(1)) + String(number)
            let candidate = prefix + baseCommand.dropFirst().prefix(CommandValidation.lengthRange.upperBound - prefix.count)
            if !existing.contains(candidate) { return candidate }
            number += 1
        }
    }

    private enum ImportError: LocalizedError {
        case invalidCommand
        var errorDescription: String? {
            "Each imported command must be unique and contain 2 to 50 characters. Check the commands and try again."
        }
    }

    private func categoryId(for name: String?, target: String?, categories: inout [Category]) -> String? {
        if let target = target { return target == "uncategory" ? nil : target }
        guard let name = name else { return nil }
        if let match = categories.first(where: { $0.name.lowercased() == name.lowercased() }) {
            return match.id
        }
        let category = Category(
            _id: storage.generateId(), name: name, description: nil, userId: nil,
            isDeleted: false, createdAt: Date().description, updatedAt: Date().description
        )
        categories.append(category)
        return category.id
    }

    /// Stage all selected attachments before committing the library. Skipped conflicts may
    /// refer to missing files and must not block the rest of the import.
    func importWithResolutions(
        shareData: ShareExportData,
        resolutions: [String: ConflictResolution],
        targetCategoryId: String?
    ) throws -> ShareImportResult {
        let revision = storage.currentRevision
        let library = try storage.snapshot()
        var snippets = library.snippets
        var categories = library.categories
        let category = categoryId(for: shareData.categoryName, target: targetCategoryId, categories: &categories)
        var existingByCommand: [String: Int] = [:]
        for index in snippets.indices {
            existingByCommand[snippets[index].command] = index
        }

        var result = ShareImportResult()
        try storage.attachments.withImport { staged in
            var usedCommands = Set<String>()
            for source in shareData.snippets {
                var command = source.command
                var replaceIndex: Int?
                if let index = existingByCommand[command] {
                    switch resolutions[command] ?? .skip {
                    case .skip:
                        result.snippetsSkipped += 1
                        continue
                    case .overwrite:
                        replaceIndex = index
                        result.snippetsOverwritten += 1
                    case .rename(let newCommand):
                        command = newCommand.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.snippetsRenamed += 1
                    }
                } else {
                    result.snippetsImported += 1
                }

                guard usedCommands.insert(command).inserted,
                      replaceIndex != nil || (existingByCommand[command] == nil &&
                        CommandValidation.lengthRange.contains(command.count)) else {
                    throw ImportError.invalidCommand
                }
                let id = replaceIndex.map { snippets[$0].id } ?? storage.generateId()
                let items = try source.richContentItems.map { try staged.decode($0, snippetId: id) }
                let now = Date().description
                let snippet = Snippet(
                    _id: id, command: command, content: source.content, description: source.description,
                    categoryId: category, userId: nil, isDeleted: false,
                    createdAt: replaceIndex.map { snippets[$0].createdAt } ?? now, updatedAt: now,
                    contentType: source.contentType, richContentItems: items
                )
                if let index = replaceIndex {
                    snippets[index] = snippet
                } else {
                    snippets.append(snippet)
                }
            }
            guard result.hasChanges else { return }
            try LocalStorageService.validate(categories: categories, snippets: snippets)
            try storage.replaceLibrary(categories: categories, snippets: snippets, expectedRevision: revision)
        }
        return result
    }
}
