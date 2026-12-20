import SwiftUI

struct ModernSnippetSearchView: View {
    let onInsert: (Snippet) -> Void
    let onCancel: () -> Void

    @StateObject private var search = SnippetRanking(
        snippets: LocalStorageService.shared.loadSnippets(),
        recentCommands: ModernSnippetSearchView.recentCommands()
    )

    private static func recentCommands() -> [String] {
        UsageTracker.shared.getRecentlyUsedSnippets(limit: .max).map { $0.snippetCommand }
    }

    private func insertSelection() {
        if let snippet = search.selectedSnippet {
            onInsert(snippet)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            DSDivider()
            HStack(spacing: 0) {
                snippetList
                Rectangle()
                    .fill(DSColors.border)
                    .frame(width: 1)
                snippetDetail
            }
        }
        .frame(width: 880, height: 600)
        .dsModalBackground(cornerRadius: DSRadius.lg)
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SnippetsUpdated"))) { notification in
            if let snippets = notification.object as? [Snippet] {
                search.updateSnippets(snippets)
            }
        }
        .onReceive(UsageTracker.shared.objectWillChange) { _ in
            search.updateRecentCommands(Self.recentCommands())
        }
    }

    private var searchHeader: some View {
        HStack(spacing: DSSpacing.md) {
            searchField
            Spacer()
            resultCount
            keyboardHints
        }
        .padding(.horizontal, DSSpacing.xl)
        .padding(.vertical, DSSpacing.lg)
        .background(DSColors.windowBackground)
    }

    private var searchField: some View {
        HStack(spacing: DSSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: DSIconSize.md))
                .foregroundColor(DSColors.textTertiary)

            QuickSearchTextField(
                text: $search.query,
                onMove: search.move,
                onSubmit: insertSelection,
                onCancel: onCancel
            )

            if !search.query.isEmpty {
                Button(action: { search.query = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: DSIconSize.sm))
                        .foregroundColor(DSColors.textTertiary)
                }
                .buttonStyle(PlainButtonStyle())
                .transition(.opacity)
            }
        }
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, DSSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: DSRadius.md)
                .fill(DSColors.controlBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.md)
                .stroke(DSColors.borderSubtle, lineWidth: 1)
        )
        .frame(minWidth: 300)
    }

    private var resultCount: some View {
        Group {
            if !search.query.isEmpty {
                Text("\(search.results.count) result\(search.results.count == 1 ? "" : "s")")
                    .font(DSTypography.captionMedium)
                    .foregroundColor(DSColors.textTertiary)
            }
        }
    }

    private var keyboardHints: some View {
        HStack(spacing: DSSpacing.md) {
            HStack(spacing: DSSpacing.xxs) {
                DSShortcutBadge(keys: ["Enter"])
                Text("Insert")
                    .font(DSTypography.caption)
                    .foregroundColor(DSColors.textTertiary)
            }

            HStack(spacing: DSSpacing.xxs) {
                DSShortcutBadge(keys: ["Esc"])
                Text("Close")
                    .font(DSTypography.caption)
                    .foregroundColor(DSColors.textTertiary)
            }
        }
    }

    private var snippetList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DSSpacing.xxxs) {
                    ForEach(search.sections) { section in
                        if section.id != .other || search.sections.count > 1 {
                            Text(section.id.rawValue)
                                .font(DSTypography.sectionHeader)
                                .foregroundColor(DSColors.textSecondary)
                                .padding(.horizontal, DSSpacing.md)
                                .padding(.vertical, DSSpacing.xs)
                        }
                        ForEach(section.snippets) { snippet in
                            QuickSearchRow(
                                snippet: snippet,
                                isSelected: search.selectedSnippet?.id == snippet.id,
                                isFavorite: section.id == .favorites,
                                onSelect: { search.select(snippet.id) },
                                onInsert: {
                                    if let current = search.results.first(where: { $0.id == snippet.id }) {
                                        onInsert(current)
                                    }
                                },
                                onToggleFavorite: { search.toggleFavorite(snippet.id) }
                            )
                            .id(snippet.id)
                        }
                    }
                }
                .padding(DSSpacing.sm)
            }
            .onChange(of: search.selectedIndex) { _ in
                if let id = search.selectedSnippet?.id {
                    proxy.scrollTo(id)
                }
            }
            .onChange(of: search.query) { _ in
                if let first = search.results.first {
                    proxy.scrollTo(first.id)
                }
            }
        }
        .frame(width: 360)
        .background(DSColors.surfaceSecondary)
    }

    @ViewBuilder
    private var snippetDetail: some View {
        if let snippet = search.selectedSnippet {
            QuickSearchSnippetDetail(snippet: snippet, onInsert: insertSelection)
                .frame(minWidth: 480)
        } else {
            SearchEmptyStateView()
                .frame(minWidth: 480)
        }
    }
}

private struct QuickSearchRow: View {
    let snippet: Snippet
    let isSelected: Bool
    let isFavorite: Bool
    let onSelect: () -> Void
    let onInsert: () -> Void
    let onToggleFavorite: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: DSSpacing.md) {
            HStack(spacing: DSSpacing.md) {
                snippetIcon
                snippetInfo
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2, perform: onInsert)
            .onTapGesture(perform: onSelect)

            Button(action: onToggleFavorite) {
                Image(systemName: isFavorite ? "star.fill" : "star")
                    .font(.system(size: DSIconSize.md))
                    .foregroundColor(isFavorite ? DSColors.warning : DSColors.textTertiary)
                    .frame(width: DSSpacing.xxl, height: DSSpacing.xxl)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
        }
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, DSSpacing.sm)
        .background(RoundedRectangle(cornerRadius: DSRadius.md).fill(backgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.md)
                .stroke(isSelected ? DSColors.accent.opacity(0.4) : Color.clear, lineWidth: 2)
                .allowsHitTesting(false)
        )
        .onHover { isHovered = $0 }
    }

    private var snippetIcon: some View {
        ZStack {
            Circle()
                .fill(isSelected ? DSColors.accent.opacity(0.2) : DSColors.surfaceSecondary)
                .frame(width: 36, height: 36)

            Text(String(snippet.command.prefix(1)).uppercased())
                .font(.system(size: 14, weight: isSelected ? .bold : .semibold, design: .rounded))
                .foregroundColor(isSelected ? DSColors.accent : DSColors.textSecondary)
        }
    }

    private var snippetInfo: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xxxs) {
            Text(snippet.command)
                .font(DSTypography.label)
                .foregroundColor(DSColors.textPrimary)
                .lineLimit(1)

            if let description = snippet.description, !description.isEmpty {
                Text(description)
                    .font(DSTypography.caption)
                    .foregroundColor(DSColors.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    private var backgroundColor: Color {
        if isSelected {
            return DSColors.selectedBackground
        } else if isHovered {
            return DSColors.hoverBackground
        }
        return Color.clear
    }
}
