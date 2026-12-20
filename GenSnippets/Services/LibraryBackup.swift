import Foundation

extension LocalStorageService {
    struct ExportData: Codable {
        let categories: [Category]
        let snippets: [Snippet]
        let exportDate: Date
        let version: String

        /// Local only. A file cannot authorize replacing changes made since the preview.
        var previewRevision: UInt64?
        enum CodingKeys: String, CodingKey { case categories, snippets, exportDate, version }
    }

    enum BackupError: LocalizedError {
        case invalidLibrary, libraryChanged, unsupportedVersion

        var errorDescription: String? {
            switch self {
            case .invalidLibrary:
                return "The library contains incomplete records or duplicate IDs. No backup was applied."
            case .libraryChanged:
                return "Your library changed. Reopen the backup to review it before restoring."
            case .unsupportedVersion:
                return "This backup version is not supported. Try a newer version of GenSnippets."
            }
        }
    }

    static func validate(categories: [Category], snippets: [Snippet]) throws {
        guard categories.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }),
              Set(categories.map(\.id)).count == categories.count,
              Set(snippets.map(\.id)).count == snippets.count,
              snippets.allSatisfy({ snippet in
                  !snippet.id.isEmpty && !snippet.command.isEmpty &&
                  !snippet.id.contains("/") && !snippet.id.contains("\0") &&
                  (snippet.actualContentType == .plainText || snippet.hasRichContent)
              }) else { throw BackupError.invalidLibrary }
    }

    private func portableCopy(of library: ExportData) throws -> ExportData {
        try Self.validate(library)
        let portable = try library.snippets.map { snippet in
            try snippet.mappingAttachments { try attachments.encode($0) }
        }
        return ExportData(categories: library.categories, snippets: portable,
                                exportDate: library.exportDate, version: library.version)
    }

    func writeBackup(to url: URL) throws {
        let backup = try portableCopy(of: snapshot())
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(backup).write(to: url, options: .atomic)
    }

    func readBackup(from url: URL) throws -> ExportData {
        let revision = currentRevision
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Validate attachments before asking for confirmation and freeze legacy file references.
        let decoded = try decoder.decode(ExportData.self, from: Data(contentsOf: url))
        var backup = try portableCopy(of: decoded)
        backup.previewRevision = revision
        return backup
    }

    private static func validate(_ data: ExportData) throws {
        guard ["1.0", "2.0"].contains(data.version) else { throw BackupError.unsupportedVersion }
        try validate(categories: data.categories, snippets: data.snippets)
    }

    func restoreBackup(_ backup: ExportData) throws {
        try Self.validate(backup)
        let revision = backup.previewRevision ?? currentRevision
        try attachments.withImport { staged in
            let restored = try backup.snippets.map { snippet in
                try snippet.mappingAttachments { try staged.decode($0, snippetId: snippet.id) }
            }
            try replaceLibrary(categories: backup.categories, snippets: restored, expectedRevision: revision)
        }
    }
}

private extension Snippet {
    /// Normalize legacy single-item records too, without exporting a stale path alongside the bytes.
    func mappingAttachments(_ transform: ([RichContentItem]) throws -> [RichContentItem]) rethrows -> Snippet {
        let items = allRichContentItems
        guard !items.isEmpty else { return self }
        return Snippet(
            _id: id, command: command, content: content, description: description, categoryId: categoryId,
            userId: userId, isDeleted: isDeleted, createdAt: createdAt, updatedAt: updatedAt,
            contentType: contentType, richContentItems: try transform(items)
        )
    }
}
