import Foundation
import AppKit
import UniformTypeIdentifiers

// MARK: - Rich Content Service
final class RichContentService {

    static let shared = RichContentService(directory: FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask
    ).first!.appendingPathComponent("GenSnippets/RichContent", isDirectory: true))

    let richContentDirectory: URL

    init(directory: URL) {
        richContentDirectory = directory
        createRichContentDirectoryIfNeeded()
    }

    private func createRichContentDirectoryIfNeeded() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: richContentDirectory.path) {
            try? fm.createDirectory(at: richContentDirectory, withIntermediateDirectories: true)
        }
    }

    // MARK: - Image Storage (file-based)

    func storeImage(_ image: NSImage, for snippetId: String) -> (path: String, mimeType: String)? {
        guard let tiffData = image.tiffRepresentation,
              let bitmapRep = NSBitmapImageRep(data: tiffData),
              let pngData = bitmapRep.representation(using: .png, properties: [:]) else {
            return nil
        }

        let fileName = "\(snippetId)_\(UUID().uuidString).png"
        let destURL = richContentDirectory.appendingPathComponent(fileName)

        do {
            try pngData.write(to: destURL)
            return (destURL.path, "image/png")
        } catch {
            print("[RichContentService] Failed to store image: \(error)")
            return nil
        }
    }

    func storeImageFromPath(_ path: String, for snippetId: String) -> (path: String, mimeType: String)? {
        let sourceURL = URL(fileURLWithPath: path)
        let ext = sourceURL.pathExtension
        let fileName = "\(snippetId)_\(UUID().uuidString).\(ext)"
        let destURL = richContentDirectory.appendingPathComponent(fileName)

        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            let mimeType = mimeTypeForPath(path)
            return (destURL.path, mimeType)
        } catch {
            print("[RichContentService] Failed to store image from path: \(error)")
            return nil
        }
    }

    func loadImage(from base64: String) -> NSImage? {
        guard let data = Data(base64Encoded: base64) else { return nil }
        return NSImage(data: data)
    }

    /// Smart loader: tries file path first (new format), falls back to Base64 (legacy)
    func loadImageSmart(from data: String) -> NSImage? {
        // Try file path first (new format)
        if FileManager.default.fileExists(atPath: data),
           let imageData = try? Data(contentsOf: URL(fileURLWithPath: data)) {
            return NSImage(data: imageData)
        }
        // Fallback: Base64 (legacy)
        return loadImage(from: data)
    }

    /// Check if data looks like a file path (vs Base64)
    func isFilePath(_ data: String) -> Bool {
        return data.hasPrefix("/") && FileManager.default.fileExists(atPath: data)
    }

    // MARK: - File Storage

    func storeFile(_ sourceURL: URL, for snippetId: String) -> (path: String, mimeType: String)? {
        // Editors stage files before Save. Each pick must leave the saved version intact.
        let original = sourceURL.lastPathComponent
        let suffix = original.utf8.count <= 160 ? original : "attachment." + sourceURL.pathExtension
        let fileName = "\(snippetId)_\(UUID().uuidString)_\(suffix)"
        let destURL = richContentDirectory.appendingPathComponent(fileName)

        do {
            let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  !snippetId.contains("/") else { return nil }
            try FileManager.default.copyItem(at: sourceURL, to: destURL)
            let mimeType = mimeTypeForPath(sourceURL.path)
            return (destURL.path, mimeType)
        } catch {
            print("[RichContentService] Failed to store file: \(error)")
            return nil
        }
    }

    func loadFileURL(from path: String) -> URL? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return url
    }

    func image(from attachment: NSTextAttachment) -> NSImage? {
        if let data = attachment.fileWrapper?.regularFileContents, let image = NSImage(data: data) {
            return image
        }
        return attachment.image
    }

    /// Resolve dynamic keywords ({time}, {uuid}, {clipboard}, {dd/mm/yyyy}, …) in the text runs of an
    /// inline document, preserving image attachments and per-run formatting.
    ///
    /// Built by SEGMENTS into a fresh string — never mutated in place during enumeration (length-changing
    /// edits would shift later ranges) and never applies one run's attributes to a multi-run span.
    /// Limitations (inline mode): {cursor} is left as literal text — a single rich paste can't position the
    /// caret; {{metafield}} interactive dialogs run only on the pure plain-text expansion path. Both still
    /// work fully on plain-text snippets. A keyword split across two style runs won't resolve (rare).
    ///
    /// Clipboard keywords resolve from the coordinator's original snapshot, never from the transient
    /// snippet currently stored on NSPasteboard.general.
    func resolveKeywords(in attr: NSAttributedString, previousClipboard: String?, metafieldValues: [String: String] = [:]) -> NSAttributedString {
        // Fast exit when there are no keyword braces at all.
        guard attr.string.contains("{") else { return attr }

        let result = NSMutableAttributedString()
        let fullRange = NSRange(location: 0, length: attr.length)
        attr.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
            if value != nil {
                // image/file attachment run → copy verbatim, never process
                result.append(attr.attributedSubstring(from: range))
                return
            }
            // plain (non-attachment) span may contain multiple style runs; resolve each run
            // independently so it keeps ITS OWN attributes (no flattening)
            attr.enumerateAttributes(in: range, options: []) { attrs, runRange, _ in
                let original = attr.attributedSubstring(from: runRange).string
                // Substitute {{field}} values first, then resolve dynamic keywords ({time}, {uuid}, …).
                let withFields = metafieldValues.isEmpty
                    ? original
                    : MetafieldService.shared.replaceMetafields(original, with: metafieldValues)
                let processed = TextReplacementService.shared.processSpecialKeywords(
                    withFields,
                    clipboardSnapshot: previousClipboard
                )
                result.append(NSAttributedString(string: processed, attributes: attrs))
            }
        }
        return result
    }

    /// Write an attributed string to the pasteboard with RTFD + RTF + plain-text fallbacks so
    /// rich-text apps get inline images while plain-text targets still receive the text.
    func writeAttributedString(_ attr: NSAttributedString, to pasteboard: NSPasteboard) {
        let full = NSRange(location: 0, length: attr.length)
        if let rtfd = try? attr.data(from: full, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]) {
            pasteboard.setData(rtfd, forType: .rtfd)
        }
        if let rtf = try? attr.data(from: full, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            pasteboard.setData(rtf, forType: .rtf)
        }
        // Also advertise the (first) image as a standalone image type. Apps that don't parse RTFD
        // attachments (Slack, Discord, web/Electron chat) read this and accept the image as an upload,
        // while RTFD-aware apps (Notes/TextEdit/Mail) still prefer RTFD and keep the inline layout.
        // Note: only the first image is exposed this way (a pasteboard holds one standalone image).
        if let image = firstImage(in: attr),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff) {
            if let png = rep.representation(using: .png, properties: [:]) {
                pasteboard.setData(png, forType: .png)
            }
            pasteboard.setData(tiff, forType: .tiff)
        }

        // Plain-text fallback for text-only targets: drop the object-replacement chars that stand
        // in for image attachments so terminals/code editors don't show stray glyphs.
        let plain = attr.string.replacingOccurrences(of: "\u{FFFC}", with: "")
        pasteboard.setString(plain, forType: .string)
    }

    /// First image attachment in an attributed string, if any (from its fileWrapper or `.image`).
    private func firstImage(in attr: NSAttributedString) -> NSImage? {
        var result: NSImage? = nil
        attr.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attr.length), options: []) { value, _, stop in
            guard let attachment = value as? NSTextAttachment, let image = self.image(from: attachment) else { return }
            result = image
            stop.pointee = true
        }
        return result
    }

    // MARK: - Create RichContentItem helpers

    func createImageItem(from image: NSImage, snippetId: String, fileName: String? = nil) -> RichContentItem? {
        guard let result = storeImage(image, for: snippetId) else { return nil }
        return RichContentItem(type: .image, data: result.path, mimeType: result.mimeType, fileName: fileName)
    }

    func createFileItem(from url: URL, for snippetId: String) -> RichContentItem? {
        guard let result = storeFile(url, for: snippetId) else { return nil }
        return RichContentItem(type: .file, data: result.path, mimeType: result.mimeType, fileName: url.lastPathComponent)
    }

    func createURLItem(urlString: String) -> RichContentItem {
        return RichContentItem(type: .url, data: urlString, mimeType: "text/uri-list")
    }

    /// Present an open panel and return file items for the chosen files (empty if cancelled).
    func pickFiles(for snippetId: String) -> [RichContentItem] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Select file(s)"
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { createFileItem(from: $0, for: snippetId) }
    }

    func createTextItem(_ text: String) -> RichContentItem {
        return RichContentItem(type: .plainText, data: text, mimeType: "text/plain")
    }

    // MARK: - Inline Rich Text (RTFD) Storage
    //
    // RTFD is persisted as a single `Data` blob written to a flat `<id>_<uuid>.rtfd` file
    // (NOT a filesystem package). The same `Data` representation is used everywhere —
    // store / load / paste / export(base64) / import — so the round-trip is byte-consistent.

    func storeRTFD(_ data: Data, for snippetId: String) -> (path: String, mimeType: String)? {
        let fileName = "\(snippetId)_\(UUID().uuidString).rtfd"
        let destURL = richContentDirectory.appendingPathComponent(fileName)
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try data.write(to: destURL)
            return (destURL.path, "text/rtfd")
        } catch {
            print("[RichContentService] Failed to store RTFD: \(error)")
            return nil
        }
    }

    func loadRTFD(from path: String) -> Data? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        return try? Data(contentsOf: URL(fileURLWithPath: path))
    }

    func createInlineRichTextItem(rtfdData: Data, snippetId: String) -> RichContentItem? {
        guard let result = storeRTFD(rtfdData, for: snippetId) else { return nil }
        return RichContentItem(type: .inlineRichText, data: result.path, mimeType: result.mimeType)
    }

    // MARK: - Inline editor load / save bridge

    /// Build the inline editor's document for any snippet kind, plus the file/url items that
    /// can't live inside the inline document (kept as separate "extras" under Option A).
    /// - plainText / no items → text-only document, no extras.
    /// - inlineRichText → the stored RTFD document, no extras.
    /// - legacy single / block → text+image runs become one inline document; url/file become extras.
    /// Drop baked foreground/background colors so loaded text follows the current theme (the editor's
    /// adaptive `labelColor` governs instead of a color frozen at save time). The app has no text-color
    /// authoring, so nothing intentional is lost.
    private func themeNeutral(_ attr: NSAttributedString) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attr)
        let full = NSRange(location: 0, length: mutable.length)
        mutable.removeAttribute(.foregroundColor, range: full)
        mutable.removeAttribute(.backgroundColor, range: full)
        return mutable
    }

    func inlineComponents(for snippet: Snippet) -> (attributed: NSAttributedString, extras: [RichContentItem]) {
        let items = snippet.allRichContentItems

        if items.count == 1, items[0].type == .inlineRichText {
            if let data = loadRTFD(from: items[0].data),
               let attr = try? NSAttributedString(
                   data: data,
                   options: [.documentType: NSAttributedString.DocumentType.rtfd],
                   documentAttributes: nil) {
                return (themeNeutral(attr), [])
            }
            return (NSAttributedString(string: snippet.content), [])
        }

        if items.isEmpty {
            return (NSAttributedString(string: snippet.content), [])
        }

        let doc = NSMutableAttributedString()
        var extras: [RichContentItem] = []
        for item in items {
            switch item.type {
            case .plainText:
                doc.append(NSAttributedString(string: item.data))
            case .image:
                if let image = loadImageSmart(from: item.data) {
                    doc.append(attachmentString(for: image))
                }
            case .url:
                // URLs are typed/kept inline as text (rich apps auto-linkify); no separate item.
                doc.append(NSAttributedString(string: item.data))
            case .file:
                extras.append(item)
            case .inlineRichText:
                if let data = loadRTFD(from: item.data),
                   let a = try? NSAttributedString(
                       data: data,
                       options: [.documentType: NSAttributedString.DocumentType.rtfd],
                       documentAttributes: nil) {
                    doc.append(themeNeutral(a))
                }
            }
        }
        return (doc, extras)
    }

    /// Centralized back-compat save rule (used by both create + edit flows — DRY).
    /// Pure text downgrades to `plainText` (preserves the dynamic-keyword + metafield fast path);
    /// a document with inline images becomes a single `.inlineRichText` item; file/url extras are
    /// appended as separate items (paste sequentially after the inline document).
    func makeStoredItems(attributed: NSAttributedString, extraItems: [RichContentItem], snippetId: String) -> (content: String, contentType: RichContentType?, items: [RichContentItem]?) {
        let text = attributed.string
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAttachment = containsAttachment(attributed)
        let hasInline = !trimmed.isEmpty || hasAttachment

        if !hasInline {
            // No inline document — only extras (or nothing).
            guard !extraItems.isEmpty else { return ("", nil, nil) }
            if extraItems.count == 1 {
                let it = extraItems[0]
                return (singleItemContent(it), it.type, [it])
            }
            return (summarize(extraItems), extraItems[0].type, extraItems)
        }

        // Pure text (no images, no extras) → plainText fast path.
        if !hasAttachment, extraItems.isEmpty {
            return (trimmed, nil, nil)
        }

        // Inline document (with images and/or extras). Strip the editor's preview-only image
        // down-scaling so the stored RTFD — and every expansion/paste from it — keeps full size.
        let serializable = storableCopy(of: attributed)
        guard let rtfd = try? serializable.data(
                from: NSRange(location: 0, length: serializable.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]),
              let inlineItem = createInlineRichTextItem(rtfdData: rtfd, snippetId: snippetId) else {
            return (text, nil, nil) // fallback to plain text if RTFD serialization fails
        }

        if extraItems.isEmpty {
            return (text, .inlineRichText, [inlineItem])
        }
        let items = [inlineItem] + extraItems
        return (summarize(items), .inlineRichText, items)
    }

    /// True if the attributed string contains any attachment (inline image/file).
    func containsAttachment(_ attr: NSAttributedString) -> Bool {
        var found = false
        attr.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attr.length), options: []) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    /// Build an inline image attachment that BOTH displays in NSTextView AND serializes into RTFD.
    /// A bare `attachment.image = …` renders on screen but is dropped by RTFD serialization (RTFD
    /// embeds attachments via their fileWrapper), so back the attachment with a PNG fileWrapper.
    func attachmentString(for image: NSImage) -> NSAttributedString {
        let attachment = NSTextAttachment()
        if let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            let wrapper = FileWrapper(regularFileWithContents: png)
            wrapper.preferredFilename = "\(UUID().uuidString).png"
            attachment.fileWrapper = wrapper
        } else {
            attachment.image = image
        }
        return NSAttributedString(attachment: attachment)
    }

    /// Prepare `attr` for storage. Two preview-only concerns must NOT leak into the stored RTFD:
    /// (1) the editor's image down-scaling — rebuild each fileWrapper-backed attachment as a plain one
    /// carrying only the full-res fileWrapper (no scaled image, zeroed bounds); and (2) the editor's
    /// adaptive text color — strip foreground/background colors so expansion uses the target app's own
    /// text color (never a frozen white/black that could be invisible there).
    private func storableCopy(of attr: NSAttributedString) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attr)
        let full = NSRange(location: 0, length: mutable.length)
        mutable.removeAttribute(.foregroundColor, range: full)
        mutable.removeAttribute(.backgroundColor, range: full)

        // Collect ranges first — mutating attributes during enumeration is unsafe.
        var scaled: [(range: NSRange, wrapper: FileWrapper)] = []
        mutable.enumerateAttribute(.attachment, in: full, options: []) { value, range, _ in
            if let att = value as? NSTextAttachment, let wrapper = att.fileWrapper, wrapper.regularFileContents != nil {
                scaled.append((range, wrapper))
            }
        }
        for entry in scaled {
            let fresh = NSTextAttachment()
            fresh.fileWrapper = entry.wrapper
            // No scaled image + .zero bounds → TextKit/RTFD use the image's native size.
            mutable.removeAttribute(.attachment, range: entry.range)
            mutable.addAttribute(.attachment, value: fresh, range: entry.range)
        }
        return mutable
    }

    private func singleItemContent(_ item: RichContentItem) -> String {
        switch item.type {
        case .url: return item.data
        case .file: return "[File: \(item.fileName ?? "file")]"
        case .image: return "[Image]"
        case .plainText: return item.data
        case .inlineRichText: return "[Rich Text]"
        }
    }

    /// Human-readable summary of a mixed block list, used as `Snippet.content`
    /// when the snippet is stored as rich content (e.g. "[2 text · 1 image · 1 file]").
    func summarize(_ items: [RichContentItem]) -> String {
        guard !items.isEmpty else { return "" }

        // Count per type, preserving a stable order for display
        let order: [RichContentType] = [.inlineRichText, .plainText, .image, .url, .file]
        let labels: [RichContentType: String] = [
            .inlineRichText: "rich text", .plainText: "text", .image: "image", .url: "link", .file: "file"
        ]

        var counts: [RichContentType: Int] = [:]
        for item in items {
            counts[item.type, default: 0] += 1
        }

        let parts = order.compactMap { type -> String? in
            guard let count = counts[type], count > 0 else { return nil }
            return "\(count) \(labels[type] ?? type.rawValue)"
        }

        return "[\(parts.joined(separator: " · "))]"
    }

    // MARK: - Pasteboard Helpers
    //
    // Shared with TextReplacementService.insertText — a full-item backup (not just the string
    // representation) so expanding a snippet never destroys a non-text clipboard (image, file, URL)
    // the user had copied.

    struct PasteboardBackup {
        var items: [[NSPasteboard.PasteboardType: Data]] = []
    }

    func backupPasteboard() -> PasteboardBackup {
        var backup = PasteboardBackup()
        let pasteboard = NSPasteboard.general

        for item in pasteboard.pasteboardItems ?? [] {
            var itemData: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    itemData[type] = data
                }
            }
            backup.items.append(itemData)
        }

        return backup
    }

    /// Restore a full pasteboard backup, but only if the pasteboard still holds `expectedChangeCount`
    /// (nothing — a new user copy — wrote to it since). Falls back to `previousClipboardString` when
    /// the backup captured no items (empty clipboard before expansion).
    func restorePasteboardIfUnchanged(_ backup: PasteboardBackup, expectedChangeCount: Int, previousClipboardString: String?) {
        guard NSPasteboard.general.changeCount == expectedChangeCount else { return }
        restorePasteboardNow(backup, previousClipboardString: previousClipboardString)
    }

    /// Restore a full pasteboard backup immediately, no changeCount guard. Use only when no paste
    /// has been posted yet (e.g. aborting before Cmd+V because our own write never settled) — at
    /// that point there's nothing to race against, so an unconditional restore is safe.
    func restorePasteboardNow(_ backup: PasteboardBackup, previousClipboardString: String?) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if !backup.items.isEmpty {
            for itemData in backup.items {
                let item = NSPasteboardItem()
                for (type, data) in itemData {
                    item.setData(data, forType: type)
                }
                pasteboard.writeObjects([item])
            }
        } else if let previous = previousClipboardString {
            pasteboard.setString(previous, forType: .string)
        }
    }


    // MARK: - MIME Type Detection

    private func mimeTypeForPath(_ path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()

        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "pdf": return "application/pdf"
        case "html", "htm": return "text/html"
        case "txt": return "text/plain"
        case "json": return "application/json"
        case "xml": return "application/xml"
        case "zip": return "application/zip"
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "xls": return "application/vnd.ms-excel"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        default: return "application/octet-stream"
        }
    }

    // MARK: - Migration (Base64 → File)

    /// Migrate a snippet's image data from Base64 to file-based storage.
    /// Handles both `richContentItems` (multi-item) and legacy `richContentData` (single-item).
    /// Returns updated snippet if migration was needed, nil otherwise.
    func migrateSnippetImages(_ snippet: Snippet) -> Snippet? {
        // Case 1: Multi-item format (richContentItems)
        if let items = snippet.richContentItems, !items.isEmpty {
            var migrated = false
            var updatedItems: [RichContentItem] = []

            for item in items {
                if item.type == .image && !isFilePath(item.data),
                   let imageData = Data(base64Encoded: item.data) {
                    let fileName = "\(snippet.id)_\(UUID().uuidString).png"
                    let destURL = richContentDirectory.appendingPathComponent(fileName)
                    do {
                        try imageData.write(to: destURL)
                        updatedItems.append(RichContentItem(
                            id: item.id, type: .image, data: destURL.path,
                            mimeType: item.mimeType, fileName: item.fileName
                        ))
                        migrated = true
                        continue
                    } catch {
                        print("[RichContentService] Migration failed for item: \(error)")
                    }
                }
                updatedItems.append(item)
            }

            guard migrated else { return nil }

            return Snippet(
                _id: snippet.id, command: snippet.command, content: snippet.content,
                description: snippet.description, categoryId: snippet.categoryId,
                userId: snippet.userId, isDeleted: snippet.isDeleted,
                createdAt: snippet.createdAt, updatedAt: snippet.updatedAt,
                contentType: snippet.contentType, richContentData: snippet.richContentData,
                richContentMimeType: snippet.richContentMimeType, richContentItems: updatedItems
            )
        }

        // Case 2: Legacy single-item format (richContentData)
        if snippet.contentType == .image,
           let base64 = snippet.richContentData, !isFilePath(base64),
           let imageData = Data(base64Encoded: base64) {
            let fileName = "\(snippet.id)_\(UUID().uuidString).png"
            let destURL = richContentDirectory.appendingPathComponent(fileName)
            do {
                try imageData.write(to: destURL)
                // Convert legacy to multi-item format with file path
                let newItem = RichContentItem(
                    type: .image, data: destURL.path,
                    mimeType: snippet.richContentMimeType ?? "image/png"
                )
                return Snippet(
                    _id: snippet.id, command: snippet.command, content: snippet.content,
                    description: snippet.description, categoryId: snippet.categoryId,
                    userId: snippet.userId, isDeleted: snippet.isDeleted,
                    createdAt: snippet.createdAt, updatedAt: snippet.updatedAt,
                    contentType: snippet.contentType, richContentData: nil,
                    richContentMimeType: nil, richContentItems: [newItem]
                )
            } catch {
                print("[RichContentService] Legacy migration failed: \(error)")
            }
        }

        return nil
    }

    // MARK: - Cleanup

    /// Only sweep after a successful launch from disk. A pending debounced save can still
    /// reference an older file on disk after an edit, deletion or interrupted restore.
    func cleanupOrphanedContent(keeping paths: Set<String>, before launch: Date) {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .addedToDirectoryDateKey]
        guard let files = try? fm.contentsOfDirectory(
            at: richContentDirectory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return }
        // Enumeration may resolve symlinked parent directories differently from the stored URL.
        let referenced = Set(paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).lastPathComponent })
        for file in files where file.lastPathComponent.contains("_") && !referenced.contains(file.lastPathComponent) {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let added = values.addedToDirectoryDate, added < launch else { continue }
            try? fm.removeItem(at: file)
        }
    }
}

// MARK: - String Extension

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
