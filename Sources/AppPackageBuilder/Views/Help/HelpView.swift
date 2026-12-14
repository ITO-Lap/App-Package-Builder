import SwiftUI
import AppKit

/// Help window: About card (name, version, developer, email) plus the user guide.
struct HelpView: View {
    @State private var selection: String? = "about"

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("About", systemImage: "info.circle").tag("about" as String?)
                Section("User Guide") {
                    ForEach(UserGuide.sections) { s in
                        Label(s.title, systemImage: s.icon).tag(s.id as String?)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 280)
        } detail: {
            ScrollView {
                Group {
                    if selection == "about" || selection == nil {
                        AboutCard()
                    } else if let s = UserGuide.sections.first(where: { $0.id == selection }) {
                        GuideSectionView(section: s)
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) { LinkedInToolbarButton() }
        }
        .frame(minWidth: 820, minHeight: 560)
        .navigationTitle("\(AppInfo.name) Help")
    }
}

struct AboutCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                AppLogoMark(size: 72)
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppInfo.name).font(.title.bold())
                    Text("Version \(AppInfo.versionDisplay)").foregroundStyle(.secondary)
                }
            }
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow { label("App name"); Text(AppInfo.name) }
                GridRow { label("Version"); Text(AppInfo.versionDisplay) }
                GridRow { label("Developer"); Text(AppInfo.developer) }
                GridRow {
                    label("Email")
                    Link(AppInfo.developerEmail, destination: AppInfo.supportMailURL)
                }
            }
            Text("Questions, bugs or feature requests? Email the developer and include the version above and, if relevant, the log at ~/Library/Logs/AppPackageBuilder/app.log.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Link(destination: AppInfo.supportMailURL) { Label("Email developer", systemImage: "envelope") }
                    .buttonStyle(.borderedProminent)
                Button {
                    let info = "\(AppInfo.name) \(AppInfo.versionDisplay)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(info, forType: .string)
                } label: { Label("Copy version info", systemImage: "doc.on.doc") }
            }
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
    }
}

struct GuideSectionView: View {
    let section: GuideSection

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(section.title, systemImage: section.icon).font(.title2.bold())
            ForEach(Array(section.blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .paragraph(let t):
                    Text(t).fixedSize(horizontal: false, vertical: true)
                case .steps(let items):
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(items.enumerated()), id: \.offset) { i, t in
                            HStack(alignment: .top, spacing: 10) {
                                Text("\(i + 1)").font(.caption.bold()).foregroundStyle(.white)
                                    .frame(width: 20, height: 20).background(Circle().fill(AppTheme.accent))
                                Text(t).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                case .bullets(let items):
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, t in
                            HStack(alignment: .top, spacing: 8) {
                                Text("•"); Text(t).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                case .note(let t):
                    Label(t, systemImage: "lightbulb")
                        .font(.callout)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 10).fill(AppTheme.accent.opacity(0.10)))
                }
            }
        }
        .textSelection(.enabled)
    }
}
