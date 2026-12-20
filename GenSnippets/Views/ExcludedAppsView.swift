import SwiftUI
import UniformTypeIdentifiers

struct ExcludedAppsView: View {
  @ObservedObject private var preferences = ExpansionPreferences.shared
  @State private var warning: String?

  var body: some View {
    VStack(alignment: .leading, spacing: DSSpacing.md) {
      HStack {
        Image(systemName: "app.dashed")
          .font(.system(size: DSIconSize.lg))
          .foregroundColor(DSColors.textSecondary)
          .frame(width: 28)
        VStack(alignment: .leading, spacing: DSSpacing.xxxs) {
          Text("Excluded Apps")
            .font(DSTypography.heading3)
          Text("Skip automatic expansion in these apps. Quick Search stays available.")
            .font(DSTypography.bodySmall)
            .foregroundColor(DSColors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer()
        Button("Add App…", action: chooseApps)
          .buttonStyle(DSButtonStyle(.secondary, size: .small))
      }
      if let warning = warning {
        Text(warning)
          .font(DSTypography.bodySmall)
          .foregroundColor(DSColors.textSecondary)
      }
      ForEach(preferences.excludedBundleIDs.sorted(), id: \.self) { id in
        HStack {
          if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
              .resizable()
              .frame(width: 20, height: 20)
            Text(FileManager.default.displayName(atPath: url.path))
              .font(DSTypography.label)
          }
          // Keep missing or uninstalled apps identifiable and removable.
          Text(id)
            .font(DSTypography.bodySmall)
            .foregroundColor(DSColors.textSecondary)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer()
          Button("Remove") { preferences.removeExclusion(bundleID: id) }
            .buttonStyle(DSButtonStyle(.ghost, size: .small))
            .accessibilityLabel("Remove \(id) from excluded apps")
        }
      }
    }
  }

  private func chooseApps() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = true
    panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
    panel.prompt = "Exclude"
    panel.message = "Choose apps where typed commands should stay as text."
    guard panel.runModal() == .OK else { return }
    warning = nil
    for url in panel.urls {
      guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else {
        warning = "Apps without a bundle identifier couldn’t be added."
        continue
      }
      guard id != Bundle.main.bundleIdentifier else {
        warning = "GenSnippets is always excluded."
        continue
      }
      preferences.exclude(bundleID: id)
    }
  }
}
