import AppKit

extension RichContentService {
    private enum PasteUnit {
        case text(String)
        case image(NSImage)
        case link(URL)
        case file(URL)
        case document(NSAttributedString)
    }

    /// Called off the main thread. The lease spans every unit, including the gaps between pastes.
    func insertRichContent(
        for snippet: Snippet,
        target: ExpansionTarget,
        metafieldValues: [String: String] = [:],
        beforeFirstPaste: @escaping () -> Bool,
        completion: @escaping (Bool) -> Void
    ) {
        guard target.isCurrent else { return completion(false) }
        let lease = ClipboardPasteCoordinator.shared.beginLease()
        let category = EdgeCaseHandler.detectAppCategory()
        let items = snippet.allRichContentItems
        var units = [PasteUnit]()
        for item in items {
            guard let parts = pasteUnits(for: item, single: items.count == 1, category: category,
                                         clipboard: lease.originalClipboardString, fields: metafieldValues) else {
                ClipboardPasteCoordinator.shared.restoreNow(lease) { completion(false) }
                return
            }
            units.append(contentsOf: parts)
        }
        guard !units.isEmpty else {
            ClipboardPasteCoordinator.shared.restoreNow(lease) { completion(false) }
            return
        }

        func paste(_ index: Int, expectedCount: Int) {
            let board = NSPasteboard.general
            let coordinator = ClipboardPasteCoordinator.shared
            guard target.isCurrent, board.changeCount == expectedCount else {
                coordinator.restoreNow(lease) { completion(false) }
                return
            }
            let written = write(units[index], to: board)
            let count = board.changeCount
            coordinator.recordWrite(changeCount: count, for: lease)
            guard written,
                  TextReplacementService.settlePasteboardWrite(category: category, ourChangeCount: count),
                  index > 0 || beforeFirstPaste(),
                  ClipboardPasteCoordinator.postSyntheticPaste(while: {
                      target.isCurrent && board.changeCount == count
                  }) else {
                coordinator.restoreNow(lease) { completion(false) }
                return
            }
            if index + 1 == units.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    coordinator.restoreIfCurrent(lease) { completion(true) }
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + (items.count == 1 ? 0.15 : 0.25)) {
                    paste(index + 1, expectedCount: count)
                }
            }
        }
        paste(0, expectedCount: lease.initialChangeCount)
    }

    private func write(_ unit: PasteUnit, to board: NSPasteboard) -> Bool {
        board.clearContents()
        switch unit {
        case .text(let text): return board.setString(text, forType: .string)
        case .image(let image): return board.writeObjects([image])
        case .file(let url): return board.writeObjects([url as NSURL])
        case .link(let url):
            board.setString(url.absoluteString, forType: .URL)
            return board.setString(url.absoluteString, forType: .string)
        case .document(let attr):
            writeAttributedString(attr, to: board)
            return board.types?.isEmpty == false
        }
    }

    private func pasteUnits(
        for item: RichContentItem, single: Bool, category: EdgeCaseHandler.AppCategory,
        clipboard: String?, fields: [String: String]
    ) -> [PasteUnit]? {
        switch item.type {
        case .plainText:
            let text = fields.isEmpty ? item.data : MetafieldService.shared.replaceMetafields(item.data, with: fields)
            return [.text(TextReplacementService.shared.processSpecialKeywords(text, clipboardSnapshot: clipboard))]
        case .image:
            return loadImageSmart(from: item.data).map { [.image($0)] }
        case .file:
            return loadFileURL(from: item.data).map { [.file($0)] }
        case .url:
            return URL(string: item.data).map { [.link($0)] }
        case .inlineRichText:
            guard let data = loadRTFD(from: item.data),
                  let doc = try? NSAttributedString(
                    data: data, options: [.documentType: NSAttributedString.DocumentType.rtfd],
                    documentAttributes: nil) else { return nil }
            let resolved = resolveKeywords(in: doc, previousClipboard: clipboard, metafieldValues: fields)
            // Keep mixed documents intact. Split a lone document in apps that accept only
            // one kind of content per paste, retaining its original text/image ordering.
            guard single else { return [.document(resolved)] }
            switch category {
            case .standard, .ide, .unknown: return [.document(resolved)]
            case .terminal, .sshSession, .passwordField: return split(resolved, includeImages: false)
            default: return split(resolved, includeImages: true)
            }
        }
    }

    private func split(_ attr: NSAttributedString, includeImages: Bool) -> [PasteUnit] {
        var units = [PasteUnit]()
        attr.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attr.length)) { value, range, _ in
            if let attachment = value as? NSTextAttachment {
                if includeImages, let image = self.image(from: attachment) {
                    units.append(.image(image))
                }
            } else {
                let text = (attr.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
                if !text.isEmpty { units.append(.text(text)) }
            }
        }
        return units
    }
}
