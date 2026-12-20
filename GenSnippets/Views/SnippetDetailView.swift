import SwiftUI
import Combine
import UniformTypeIdentifiers

struct SnippetDetailView: View {
    // A same-ID reload can change the parent selection while this editor still has a draft.
    @State private var snippet: Snippet
    @ObservedObject var snippetsViewModel: LocalSnippetsViewModel
    let categoryName: String?
    var onUpdate: (Snippet) -> Void
    var onDelete: () -> Void

    @State private var command: String
    @State private var description: String
    @State private var reloadGeneration = 0
    @State private var isSaving: Bool = false
    @State private var showDeleteAlert: Bool = false
    @StateObject private var toastManager = ToastManager.shared
    @State private var currentToast: Toast?
    @StateObject private var usageTracker = UsageTracker.shared
    @State private var focusedField: FocusedField = .none

    // Inline rich-text document (text + inline images) + secondary file/link attachments.
    @State private var attributedText: NSAttributedString
    @State private var extraItems: [RichContentItem]
    // Set true on any editor/attachment edit so command/description checks can't reset it.
    @State private var contentDirty = false
    private let inlineController = InlineRichTextController()

    enum FocusedField {
        case none
        case command
        case content
        case description
    }

    init(snippet: Snippet, snippetsViewModel: LocalSnippetsViewModel, categoryName: String? = nil, onUpdate: @escaping (Snippet) -> Void, onDelete: @escaping () -> Void) {
        self._snippet = State(initialValue: snippet)
        self.snippetsViewModel = snippetsViewModel
        self.categoryName = categoryName
        self.onUpdate = onUpdate
        self.onDelete = onDelete

        self._command = State(initialValue: snippet.command)
        self._description = State(initialValue: snippet.description ?? "")

        // Load any snippet kind (plainText / legacy single / block / inlineRichText) into the editor.
        let comps = RichContentService.shared.inlineComponents(for: snippet)
        self._attributedText = State(initialValue: comps.attributed)
        self._extraItems = State(initialValue: comps.extras)
    }

    var body: some View {
        let validation = commandValidation
        let latest = latestSnippet
        let stale = latest?.hasSameEditorContent(as: snippet) != true
        let canSave = !stale && hasChanges && !isSaving && validation.canSave && isContentValid
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: DSSpacing.xl) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: DSSpacing.xxs) {
                        Text("Edit Snippet")
                            .font(DSTypography.displaySmall)
                            .foregroundColor(DSColors.textPrimary)

                        HStack(spacing: DSSpacing.md) {
                            if let categoryName = categoryName {
                                HStack(spacing: DSSpacing.xxs) {
                                    Image(systemName: "folder")
                                        .font(.system(size: DSIconSize.xs))
                                    Text(categoryName)
                                        .font(DSTypography.caption)
                                }
                                .foregroundColor(DSColors.textSecondary)
                            }

                            // Usage Statistics
                            if let usage = usageTracker.getUsage(for: snippet.command), usage.usageCount > 0 {
                                HStack(spacing: DSSpacing.xxs) {
                                    Image(systemName: "chart.bar.fill")
                                        .font(.system(size: DSIconSize.xs))
                                    Text("Used \(usage.usageCount) time\(usage.usageCount > 1 ? "s" : "")")
                                        .font(DSTypography.caption)
                                }
                                .foregroundColor(DSColors.info.opacity(0.9))

                                HStack(spacing: DSSpacing.xxs) {
                                    Image(systemName: "clock")
                                        .font(.system(size: DSIconSize.xs))
                                    Text(usage.formattedLastUsed)
                                        .font(DSTypography.caption)
                                }
                                .foregroundColor(DSColors.textSecondary)
                            } else {
                                HStack(spacing: DSSpacing.xxs) {
                                    Image(systemName: "chart.bar")
                                        .font(.system(size: DSIconSize.xs))
                                    Text("Not used yet")
                                        .font(DSTypography.caption)
                                }
                                .foregroundColor(DSColors.textTertiary)
                            }

                            // Content Type Badge
                            if snippet.hasRichContent {
                                HStack(spacing: DSSpacing.xxs) {
                                    Image(systemName: badgeIcon)
                                        .font(.system(size: DSIconSize.xs))
                                    Text(badgeLabel)
                                        .font(DSTypography.caption)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, DSSpacing.sm)
                                .padding(.vertical, DSSpacing.xxs)
                                .background(DSColors.accent.opacity(0.15))
                                .foregroundColor(DSColors.accent)
                                .cornerRadius(DSRadius.xs)
                                .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }

                    Spacer()

                    // Responsive Action Buttons
                    if geometry.size.width > 500 {
                        HStack(spacing: DSSpacing.md) {
                            Button(action: {
                                showDeleteAlert = true
                            }) {
                                Label("Delete", systemImage: "trash")
                            }
                            .buttonStyle(DSButtonStyle(.destructive, size: .medium))
                            .disabled(stale)

                            Button(action: {
                                saveSnippet()
                            }) {
                                HStack(spacing: DSSpacing.xs) {
                                    if isSaving {
                                        ProgressView()
                                            .progressViewStyle(CircularProgressViewStyle())
                                            .scaleEffect(0.8)
                                            .frame(width: 14, height: 14)
                                    }
                                    Text(isSaving ? "Saving..." : "Save")
                                }
                                .frame(minWidth: 80)
                            }
                            .buttonStyle(DSButtonStyle(.primary, size: .medium))
                            .disabled(!canSave)
                            .opacity(canSave ? 1 : 0.6)
                            .keyboardShortcut("s", modifiers: .command)
                            .help("Save changes")
                        }
                    } else {
                        HStack(spacing: DSSpacing.sm) {
                            Button(action: {
                                showDeleteAlert = true
                            }) {
                                Image(systemName: "trash")
                                    .font(.system(size: DSIconSize.sm))
                            }
                            .buttonStyle(DSButtonStyle(.destructive, size: .small))
                            .disabled(stale)
                            .help("Delete Snippet")

                            Button(action: {
                                saveSnippet()
                            }) {
                                if isSaving {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle())
                                        .scaleEffect(0.8)
                                        .frame(width: 14, height: 14)
                                } else {
                                    Text("Save")
                                }
                            }
                            .buttonStyle(DSButtonStyle(.primary, size: .small))
                            .disabled(!canSave)
                            .opacity(canSave ? 1 : 0.6)
                            .keyboardShortcut("s", modifiers: .command)
                            .help("Save changes")
                        }
                    }
                }
                .padding(.horizontal, DSSpacing.xxl)
                .padding(.top, DSSpacing.xl)

            DSDivider()
                .padding(.horizontal, DSSpacing.lg)

            if stale {
                VStack(alignment: .leading, spacing: DSSpacing.sm) {
                    if let latest = latest {
                        Text("This snippet changed. Copy any edits you want to keep before reloading.")
                        Button("Discard Edits and Reload") { reloadEditor(from: latest) }
                    } else {
                        Text("This snippet was removed. Copy any edits you want to keep.")
                    }
                }
                .font(DSTypography.caption)
                .padding(.horizontal, DSSpacing.xxl)
            }

            // Form Fields
            ScrollView {
                VStack(alignment: .leading, spacing: DSSpacing.xl) {
                    // Command Field
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                        HStack {
                            Text("Command")
                                .font(DSTypography.label)
                                .foregroundColor(DSColors.textSecondary)

                            Text("*")
                                .font(DSTypography.label)
                                .foregroundColor(DSColors.error)
                        }

                        HStack {
                            CustomTextField(
                                placeholder: "Type the trigger text...",
                                text: $command,
                                identifier: "commandField",
                                onFocus: { focusedField = .command }
                            )
                            .font(DSTypography.code)

                            if !command.isEmpty {
                                Button(action: {
                                    command = ""
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: DSIconSize.sm))
                                        .foregroundColor(DSColors.textTertiary)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }

                        CommandFeedback(validation: validation)
                    }

                    // Content: inline rich-text document + optional file/link attachments
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                        HStack {
                            Text("Content")
                                .font(DSTypography.label)
                                .foregroundColor(DSColors.textSecondary)

                            Text("*")
                                .font(DSTypography.label)
                                .foregroundColor(DSColors.error)

                            ContentHelpButton()
                        }

                        InlineRichTextField(
                            attributedText: $attributedText,
                            controller: inlineController,
                            onAddFile: {
                                let picked = RichContentService.shared.pickFiles(for: snippet.id)
                                if !picked.isEmpty {
                                    extraItems.append(contentsOf: picked)
                                    contentDirty = true
                                }
                            },
                            onChange: { contentDirty = true }
                        )

                        SnippetFileAttachments(
                            items: $extraItems,
                            onChange: { contentDirty = true }
                        )
                    }

                    // Description Field
                    VStack(alignment: .leading, spacing: DSSpacing.sm) {
                        Text("Description (Optional)")
                            .font(DSTypography.label)
                            .foregroundColor(DSColors.textSecondary)

                        CustomTextField(
                            placeholder: "Add a description...",
                            text: $description,
                            identifier: "descriptionField",
                            onFocus: { focusedField = .description },
                            useMonospacedFont: false
                        )
                    }
                }
                .id(reloadGeneration)
                .padding(.horizontal, DSSpacing.xxl)
            }

            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toast($currentToast)
            .onChange(of: latest) { updated in
                guard let updated = updated, updated != snippet else { return }
                if updated.hasSameEditorContent(as: snippet) {
                    // Keep the draft when a move only changed the category.
                    snippet = updated
                    onUpdate(updated)
                } else if !hasChanges {
                    reloadEditor(from: updated)
                }
            }
            .alert(isPresented: $showDeleteAlert) {
                Alert(
                    title: Text("Delete Snippet"),
                    message: Text("Are you sure you want to delete this snippet? This action cannot be undone."),
                    primaryButton: .destructive(Text("Delete")) {
                        deleteSnippet()
                    },
                    secondaryButton: .cancel()
                )
            }
        }
    }

    // MARK: - Badge

    private var badgeLabel: String {
        if snippet.isInlineRichText { return "Rich Text" }
        if snippet.isMixedContent { return "Mixed" }
        return snippet.actualContentType.displayName
    }

    private var badgeIcon: String {
        if snippet.isInlineRichText { return "doc.richtext" }
        if snippet.isMixedContent { return "square.stack.3d.up" }
        return snippet.actualContentType.systemImage
    }

    // MARK: - Validation

    private var commandValidation: CommandValidation {
        CommandValidation(command, in: snippetsViewModel.snippets, editing: snippet)
    }

    private var isContentValid: Bool {
        if !attributedText.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        if RichContentService.shared.containsAttachment(attributedText) { return true }
        return !extraItems.isEmpty
    }

    private var hasChanges: Bool {
        contentDirty || command != snippet.command || description != (snippet.description ?? "")
    }

    private var latestSnippet: Snippet? {
        snippetsViewModel.snippets.first { $0.id == snippet.id }
    }

    private func reloadEditor(from latest: Snippet) {
        let components = RichContentService.shared.inlineComponents(for: latest)
        snippet = latest
        command = latest.command
        description = latest.description ?? ""
        attributedText = components.attributed
        extraItems = components.extras
        contentDirty = false
        // Remount AppKit fields so a focused field cannot retain pre-reload text or undo history.
        reloadGeneration += 1
        onUpdate(latest)
    }

    private func saveSnippet() {
        let validation = commandValidation
        guard let latest = latestSnippet, latest.hasSameEditorContent(as: snippet),
              hasChanges, !isSaving, validation.canSave, isContentValid else { return }
        isSaving = true
        defer { isSaving = false }

        // Metadata-only edits must preserve the original document, including legacy single items.
        let stored: (content: String, contentType: RichContentType?, items: [RichContentItem]?)
        if contentDirty {
            stored = RichContentService.shared.makeStoredItems(
                attributed: attributedText,
                extraItems: extraItems,
                snippetId: snippet.id
            )
            if stored.items == nil && (!extraItems.isEmpty || RichContentService.shared.containsAttachment(attributedText)) {
                currentToast = Toast(type: .error, message: "Couldn’t save the attachments. Try again.", duration: 4)
                return
            }
        } else {
            stored = (latest.content, latest.contentType, latest.richContentItems)
        }

        snippetsViewModel.updateSnippet(
            snippet.id,
            command: validation.command,
            content: stored.content,
            description: description.isEmpty ? nil : description,
            categoryId: latest.categoryId,
            contentType: stored.contentType,
            richContentData: contentDirty ? nil : latest.richContentData,
            richContentMimeType: contentDirty ? nil : latest.richContentMimeType,
            richContentItems: stored.items
        )

        guard let saved = latestSnippet, saved.command == validation.command,
              saved.content == stored.content, saved.richContentItems == stored.items,
              (saved.description ?? "") == description else {
            currentToast = Toast(type: .error, message: "Couldn’t save this snippet.", duration: 4)
            return
        }

        snippet = saved
        command = saved.command
        contentDirty = false
        onUpdate(saved)

        currentToast = Toast(type: .success, message: "Snippet saved successfully", duration: 2.0)
    }

    private func deleteSnippet() {
        guard latestSnippet?.hasSameEditorContent(as: snippet) == true else { return }
        snippetsViewModel.deleteSnippet(snippet.id)

        currentToast = Toast(type: .success, message: "Snippet deleted successfully", duration: 2.0)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            onDelete()
        }
    }

    @State private var cancellables = Set<AnyCancellable>()
}

extension Snippet {
    // A move updates the category and timestamp without changing any field the editor can write.
    func hasSameEditorContent(as other: Snippet) -> Bool {
        id == other.id && command == other.command && description == other.description &&
            content == other.content && contentType == other.contentType &&
            richContentData == other.richContentData && richContentMimeType == other.richContentMimeType &&
            richContentItems == other.richContentItems
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - Placeholder Item
struct PlaceholderItem: Identifiable {
    let id = UUID()
    let symbol: String
    let name: String
    let description: String
}

struct PlaceholderSection: Identifiable {
    let id = UUID()
    let title: String
    let icon: String
    let items: [PlaceholderItem]
}

/// Shared catalog of insertable dynamic placeholders, used by the inline editor's "Insert" menu
/// in both the Add and Edit flows (single source of truth — DRY).
enum PlaceholderCatalog {
    static let sections: [PlaceholderSection] = [
        PlaceholderSection(title: "FIELD", icon: "⌨", items: [
            PlaceholderItem(symbol: "{{field}}", name: "Input Field", description: "Prompts for a value on paste"),
            PlaceholderItem(symbol: "{{field:default}}", name: "Field with Default", description: "Pre-filled default value")
        ]),
        PlaceholderSection(title: "CURSOR", icon: "I", items: [
            PlaceholderItem(symbol: "{cursor}", name: "Cursor Position", description: "Place cursor here (text-only snippets)")
        ]),
        PlaceholderSection(title: "TIME", icon: "🕐", items: [
            PlaceholderItem(symbol: "{time}", name: "Time (HH:mm:ss)", description: "Current time with seconds"),
            PlaceholderItem(symbol: "{time:short}", name: "Time (HH:mm)", description: "Current time without seconds")
        ]),
        PlaceholderSection(title: "DATE", icon: "📅", items: [
            PlaceholderItem(symbol: "{dd/mm}", name: "Date (DD/MM)", description: "Short date format"),
            PlaceholderItem(symbol: "{dd/mm/yyyy}", name: "Date (DD/MM/YYYY)", description: "Full date format"),
            PlaceholderItem(symbol: "{yyyy-mm-dd}", name: "Date (ISO)", description: "ISO date format"),
            PlaceholderItem(symbol: "{mm/dd/yyyy}", name: "Date (US)", description: "US date format"),
            PlaceholderItem(symbol: "{datetime}", name: "Date & Time", description: "Full date and time"),
            PlaceholderItem(symbol: "{date-iso}", name: "ISO 8601", description: "Full ISO timestamp"),
            PlaceholderItem(symbol: "{weekday}", name: "Weekday", description: "Day name (Monday, Tuesday...)"),
            PlaceholderItem(symbol: "{month}", name: "Month", description: "Month name (January, February...)")
        ]),
        PlaceholderSection(title: "UTILITY", icon: "🔧", items: [
            PlaceholderItem(symbol: "{clipboard}", name: "Clipboard", description: "Paste from clipboard"),
            PlaceholderItem(symbol: "{upper}", name: "Uppercase", description: "Clipboard in UPPERCASE"),
            PlaceholderItem(symbol: "{lower}", name: "Lowercase", description: "Clipboard in lowercase"),
            PlaceholderItem(symbol: "{uuid}", name: "UUID", description: "Unique identifier"),
            PlaceholderItem(symbol: "{timestamp}", name: "Unix Timestamp", description: "Unix timestamp in seconds"),
            PlaceholderItem(symbol: "{random:1-100}", name: "Random Number", description: "Random with custom range (e.g. {random:1-1000})")
        ])
    ]
}

// MARK: - Placeholder Menu View
struct PlaceholderMenuView: View {
    let sections: [PlaceholderSection]
    let onSelect: (PlaceholderItem) -> Void

    @State private var hoveredId: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Insert Placeholder")
                .font(DSTypography.captionMedium)
                .foregroundColor(DSColors.textSecondary)
                .padding(.horizontal, DSSpacing.md)
                .padding(.vertical, DSSpacing.xs)

            DSDivider()

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        HStack(spacing: DSSpacing.xxs) {
                            Text(section.icon)
                                .font(.system(size: 10))
                            Text(section.title)
                                .font(DSTypography.caption)
                                .foregroundColor(DSColors.textTertiary)
                        }
                        .padding(.horizontal, DSSpacing.md)
                        .padding(.top, DSSpacing.xs)
                        .padding(.bottom, DSSpacing.xxxs)

                        ForEach(section.items) { placeholder in
                            Button(action: {
                                onSelect(placeholder)
                            }) {
                                HStack(spacing: DSSpacing.sm) {
                                    Text(placeholder.symbol)
                                        .font(DSTypography.code)
                                        .foregroundColor(DSColors.accent)
                                        .lineLimit(1)
                                        .frame(width: 150, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(placeholder.name)
                                            .font(DSTypography.caption)
                                            .foregroundColor(DSColors.textPrimary)

                                        Text(placeholder.description)
                                            .font(DSTypography.caption)
                                            .foregroundColor(DSColors.textTertiary)
                                    }

                                    Spacer()
                                }
                                .padding(.horizontal, DSSpacing.md)
                                .padding(.vertical, DSSpacing.xxs)
                                .background(
                                    RoundedRectangle(cornerRadius: DSRadius.sm)
                                        .fill(hoveredId == placeholder.id ? DSColors.hoverBackground : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PlainButtonStyle())
                            .onHover { isHovering in
                                withAnimation(DSAnimation.easeOut) {
                                    hoveredId = isHovering ? placeholder.id : nil
                                }
                                if isHovering {
                                    NSCursor.pointingHand.push()
                                } else {
                                    NSCursor.pop()
                                }
                            }
                        }
                        .padding(.horizontal, DSSpacing.xxs)
                    }
                }
                .padding(.vertical, DSSpacing.xxs)
            }
            .frame(maxHeight: 360)
        }
        .frame(width: 380)
        .background(DSColors.controlBackground)
    }
}

// MARK: - Custom TextField for proper cursor position handling
struct CustomTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let identifier: String
    var onFocus: (() -> Void)?
    /// Monospace fits trigger commands; plain prose (e.g. descriptions) should use the system font.
    var useMonospacedFont: Bool = true

    static var fieldEditors: [String: NSText] = [:]

    func makeNSView(context: Context) -> NSTextField {
        let textField = NSTextField()
        textField.identifier = NSUserInterfaceItemIdentifier(identifier)
        textField.placeholderString = placeholder
        textField.stringValue = text
        textField.delegate = context.coordinator
        textField.bezelStyle = .roundedBezel
        textField.font = useMonospacedFont
            ? NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            : NSFont.systemFont(ofSize: NSFont.systemFontSize)

        context.coordinator.textField = textField

        return textField
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != text && nsView.currentEditor() == nil {
            nsView.stringValue = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CustomTextField
        weak var textField: NSTextField?

        init(_ parent: CustomTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            if let textField = obj.object as? NSTextField {
                parent.text = textField.stringValue
            }
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocus?()

            if let textField = obj.object as? NSTextField,
               let fieldEditor = textField.currentEditor() {
                CustomTextField.fieldEditors[parent.identifier] = fieldEditor
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            CustomTextField.fieldEditors.removeValue(forKey: parent.identifier)
        }
    }
}
