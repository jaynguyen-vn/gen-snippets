import SwiftUI

// MARK: - Modern Snippet Content
struct QuickSearchSnippetDetail: View {
    let snippet: Snippet
    let onInsert: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            DSDivider()
            content
        }
    }

    private var header: some View {
        HStack(spacing: DSSpacing.lg) {
            snippetTitle
            Spacer()
            insertButton
        }
        .padding(.horizontal, DSSpacing.xxl)
        .padding(.vertical, DSSpacing.xl)
        .background(DSColors.windowBackground)
    }

    private var snippetTitle: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Text(snippet.command)
                .font(DSTypography.heading1)
                .foregroundColor(DSColors.textPrimary)

            if let description = snippet.description, !description.isEmpty {
                Text(description)
                    .font(DSTypography.caption)
                    .foregroundColor(DSColors.textSecondary)
                    .lineLimit(2)
            }
        }
    }

    private var insertButton: some View {
        Button(action: onInsert) {
            HStack(spacing: DSSpacing.xs) {
                Image(systemName: "text.insert")
                    .font(.system(size: DSIconSize.sm))
                Text("Insert")
                    .font(DSTypography.label)
            }
        }
        .buttonStyle(DSButtonStyle(.primary, size: .medium))
        .onHover { isHovered in
            if isHovered {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(snippet.content)
                    .font(DSTypography.code)
                    .foregroundColor(DSColors.textPrimary.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(DSSpacing.lg)
                    .background(
                        RoundedRectangle(cornerRadius: DSRadius.md)
                            .fill(DSColors.surfaceSecondary)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DSRadius.md)
                            .stroke(DSColors.borderSubtle, lineWidth: 1)
                    )
                    .padding(DSSpacing.xl)
            }
        }
        .background(DSColors.textBackground)
    }
}

// MARK: - Search Empty State View
struct SearchEmptyStateView: View {
    var body: some View {
        VStack(spacing: DSSpacing.lg) {
            ZStack {
                Circle()
                    .fill(DSColors.surfaceSecondary)
                    .frame(width: 88, height: 88)

                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 40))
                    .foregroundColor(DSColors.textTertiary)
            }

            VStack(spacing: DSSpacing.sm) {
                Text("No snippets found")
                    .font(DSTypography.heading2)
                    .foregroundColor(DSColors.textPrimary)

                Text("Try a different command, description or phrase.")
                    .font(DSTypography.body)
                    .foregroundColor(DSColors.textSecondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DSColors.textBackground)
    }
}
