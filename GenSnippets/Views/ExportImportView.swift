import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ExportImportView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var backups = AutomaticBackupService.shared
  @State private var activity: String?
  @State private var dialog: Dialog?

  private enum Dialog: Identifiable {
    case exported(URL)
    case confirm(BackupHistory.Preview)
    case noSafetyCopy(BackupHistory.Preview, String)
    case restored(String)
    case failed(String)

    var id: String {
      switch self {
      case .exported: return "exported"
      case .confirm: return "confirm"
      case .noSafetyCopy: return "noSafetyCopy"
      case .restored: return "restored"
      case .failed: return "failed"
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Backup & Restore")
          .font(DSTypography.displaySmall)
        Spacer()
        if let progress = activity ?? (backups.isChecking ? "Checking backups…" : nil) {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          Text(progress).font(DSTypography.bodySmall).foregroundColor(DSColors.textSecondary)
        }
        Button("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
          .disabled(activity != nil)
      }
      .padding(.horizontal, DSSpacing.xxl)
      .padding(.vertical, DSSpacing.xl)

      DSDivider()
      ScrollView {
        VStack(alignment: .leading, spacing: DSSpacing.lg) {
          localBackups
          DSDivider()
          actionRow(
            "Export Backup", icon: "square.and.arrow.up",
            description: "Save all categories, snippets and attachments to a JSON file.",
            button: "Export to File…", action: exportBackup
          )
          DSDivider()
          actionRow(
            "Restore from File", icon: "square.and.arrow.down",
            description: "Review a JSON backup before replacing your entire library.",
            button: "Choose File…", action: chooseBackup
          )
        }
        .padding(DSSpacing.xxl)
        .disabled(activity != nil || backups.isChecking)
      }
    }
    .frame(width: 560, height: 460)
    .background(DSColors.windowBackground)
    .interactiveDismissDisabled(activity != nil)
    .onAppear { backups.refresh() }
    .alert(item: $dialog, content: alert)
  }

  private var localBackups: some View {
    let versions = backups.status.versions
    let directory = backups.history.directory
    return VStack(alignment: .leading, spacing: DSSpacing.md) {
      Toggle("Daily Backups", isOn: Binding(get: { backups.isEnabled }, set: { backups.setEnabled($0) }))
        .font(DSTypography.heading2)
        .toggleStyle(.switch)
      Text("GenSnippets keeps the latest \(BackupHistory.limit) daily and pre-restore backups on this Mac.")
        .font(DSTypography.body)
        .foregroundColor(DSColors.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        if let latest = versions.first {
          Text("Last backup: \(latest.date.formatted(date: .abbreviated, time: .shortened))")
            .font(DSTypography.label)
          Spacer()
          Menu("Restore Version…") {
            ForEach(versions) { version in
              let date = version.date.formatted(date: .abbreviated, time: .standard)
              let type = version.kind == .daily ? "Daily" : "Before restore"
              Button("\(date) · \(type)") { preview(version.url) }
            }
          }
          .fixedSize()
        } else {
          Text("No local backups yet.").font(DSTypography.label)
        }
      }
      HStack {
        Text((directory.path as NSString).abbreviatingWithTildeInPath)
          .font(DSTypography.bodySmall)
          .foregroundColor(DSColors.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        Spacer()
        if let latest = versions.first {
          Button("Show in Finder") { reveal(latest.url) }
            .buttonStyle(.link)
            .fixedSize()
        }
      }
      if let error = backups.status.error {
        HStack {
          Label("Local backup error. \(error)", systemImage: "exclamationmark.triangle")
            .font(DSTypography.body)
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Retry") { backups.refresh() }
        }
        .padding(DSSpacing.md)
        .background(DSColors.errorBackground)
        .cornerRadius(DSRadius.md)
      }
    }
  }

  private func actionRow(
    _ title: String, icon: String, description: String, button: String, action: @escaping () -> Void
  ) -> some View {
    HStack(spacing: DSSpacing.lg) {
      Image(systemName: icon)
        .font(.system(size: DSIconSize.lg))
        .foregroundColor(DSColors.accent)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: DSSpacing.xs) {
        Text(title).font(DSTypography.heading2)
        Text(description)
          .font(DSTypography.body)
          .foregroundColor(DSColors.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
      Button(button, action: action).fixedSize()
    }
  }

  private func alert(_ dialog: Dialog) -> Alert {
    switch dialog {
    case .exported(let url):
      return Alert(
        title: Text("Backup Saved"), message: Text(url.lastPathComponent),
        primaryButton: .default(Text("OK")),
        secondaryButton: .default(Text("Show in Finder")) { reveal(url) }
      )
    case .confirm(let preview):
      let data = preview.data
      let current = counts(preview.currentCategories, preview.currentSnippets)
      let replacement = counts(data.categories.count, data.snippets.count)
      let date = data.exportDate.formatted(date: .abbreviated, time: .standard)
      let message = """
      Current library: \(current)
      Backup: \(replacement)
      \(preview.fileName) · \(date)

      This replaces all categories, snippets and attachments. GenSnippets will first save a local copy of any current data.
      """
      return Alert(
        title: Text("Replace Your Library?"), message: Text(message),
        primaryButton: .cancel(),
        secondaryButton: .destructive(Text("Replace Library")) { restore(preview) }
      )
    case .noSafetyCopy(let preview, let reason):
      return Alert(
        title: Text("Restore Without a Safety Copy?"),
        message: Text("\(reason)\n\nNo safety copy was saved. If you continue, current changes may be lost permanently."),
        primaryButton: .cancel(),
        secondaryButton: .destructive(Text("Restore Without Copy")) { restore(preview, withoutSafetyCopy: true) }
      )
    case .restored(let result):
      return Alert(title: Text("Library Restored"), message: Text(result), dismissButton: .default(Text("OK")))
    case .failed(let message):
      return Alert(title: Text("Operation Failed"), message: Text(message), dismissButton: .default(Text("OK")))
    }
  }

  private func counts(_ categories: Int, _ snippets: Int) -> String {
    let category = categories == 1 ? "category" : "categories"
    let snippet = snippets == 1 ? "snippet" : "snippets"
    return "\(categories) \(category), \(snippets) \(snippet)"
  }

  private func exportBackup() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.json]
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    panel.nameFieldStringValue = "GenSnippets_Export_\(formatter.string(from: Date())).json"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    perform("Exporting…") {
      try await backups.history.export(to: url)
      return .exported(url)
    }
  }

  private func chooseBackup() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = false
    panel.prompt = "Review Backup"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    preview(url)
  }

  private func preview(_ url: URL) {
    perform("Reading backup…") {
      .confirm(try await backups.history.preview(from: url))
    }
  }

  private func restore(_ preview: BackupHistory.Preview, withoutSafetyCopy: Bool = false) {
    perform("Restoring…") {
      do {
        try await backups.restore(preview, withoutSafetyCopy: withoutSafetyCopy)
        return .restored(counts(preview.data.categories.count, preview.data.snippets.count))
      } catch let error as BackupHistory.SafetyCopyFailure {
        return .noSafetyCopy(preview, error.localizedDescription)
      }
    }
  }

  private func perform(_ label: String, work: @escaping @MainActor () async throws -> Dialog) {
    guard activity == nil else { return }
    activity = label
    Task {
      defer { activity = nil }
      do {
        dialog = try await work()
      } catch {
        dialog = .failed(error.localizedDescription)
      }
    }
  }

  private func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}
