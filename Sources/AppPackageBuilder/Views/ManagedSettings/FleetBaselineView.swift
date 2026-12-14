import SwiftUI
import AppKit

struct FleetBaselineView: View {
    @StateObject private var viewModel = FleetBaselineViewModel()
    /// Called when the admin picks an app to configure in Managed Settings.
    let onOpenApp: (URL) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                scanCard

                if let error = viewModel.errorMessage {
                    Text(error).font(.caption).foregroundStyle(.red)
                }

                if viewModel.scannedAt != nil && !viewModel.isScanning {
                    findingsCard
                    matrixCard
                    appsCard
                    exportCard
                }
            }
            .padding(20)
        }
    }

    // MARK: - Scan

    private var scanCard: some View {
        SectionCard(title: "Fleet Baseline") {
            Text("Scan a folder of applications and consolidate what they declare: protected-data usage, extensions, background items, and unsigned apps. Nothing is installed or changed.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Scan /Applications") { viewModel.startScan(directory: URL(fileURLWithPath: "/Applications")) }
                    .buttonStyle(.interactiveProminent)
                    .disabled(viewModel.isScanning)
                Button("Choose Folder…") { viewModel.chooseFolderAndScan() }
                    .buttonStyle(.interactive)
                    .disabled(viewModel.isScanning)
                if viewModel.isScanning {
                    Button("Cancel") { viewModel.cancelScan() }.buttonStyle(.interactive)
                    ProgressView().controlSize(.small)
                }
            }
            if !viewModel.progressText.isEmpty {
                Text(viewModel.progressText).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Results

    private var findingsCard: some View {
        SectionCard(title: "Findings") {
            if viewModel.findings.isEmpty {
                Text("No findings.").font(.caption).foregroundStyle(.green)
            } else {
                ForEach(viewModel.findings) { finding in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(finding.title).font(.subheadline).bold()
                            Spacer()
                            Text(finding.severity.label)
                                .font(.caption2).bold()
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(color(for: finding.severity).opacity(0.15))
                                .foregroundStyle(color(for: finding.severity))
                                .clipShape(Capsule())
                        }
                        Text(finding.detail).font(.caption).foregroundStyle(.secondary)
                        if !finding.apps.isEmpty {
                            Text(finding.apps.joined(separator: ", ")).font(.caption2).textSelection(.enabled)
                        }
                    }
                    .padding(10)
                    .background(.background)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                }
            }
        }
    }

    private var matrixCard: some View {
        SectionCard(title: "Declared Privacy Services") {
            if viewModel.matrix.isEmpty {
                Text("No scanned app declares a protected-data service.").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.matrix) { row in
                    HStack(alignment: .top) {
                        Text("\(row.service.displayName) (\(row.service.riskLevel.label))").font(.caption).bold()
                            .frame(width: 190, alignment: .leading)
                        Text(row.apps.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var appsCard: some View {
        SectionCard(title: "Apps by Exposure (\(viewModel.entries.count))") {
            ForEach(Array(viewModel.entries.enumerated()), id: \.element.id) { index, entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.signature.appName).font(.subheadline).bold()
                        Text("\(entry.signature.bundleIdentifier ?? "no bundle ID") · \(entry.signature.declaredPrivacyServices.count) service(s) · \(entry.extensions.count) extension(s) · \(entry.backgroundItems.count) background item(s)")
                            .font(.caption2).foregroundStyle(.secondary)
                        Text("Suggested: \(FleetAnalyzer.recommendationSummary(for: entry))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(entry.exposureScore)").font(.caption).bold()
                    Button("Configure…") { onOpenApp(URL(fileURLWithPath: entry.signature.appPath)) }
                        .buttonStyle(.interactive)
                }
                .padding(8)
                .background(.background)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
                .tiltOnHover(maxDegrees: 2)
                .staggeredAppear(index)
            }
            if !viewModel.failures.isEmpty {
                Text("\(viewModel.failures.count) app(s) could not be scanned.").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var exportCard: some View {
        SectionCard(title: "Export") {
            HStack {
                Button("Export CSV and Report…") { chooseDirectoryAndExport() }
                    .buttonStyle(.interactive)
                if let first = viewModel.lastExportURLs.first {
                    Text("Wrote \(viewModel.lastExportURLs.count) files to \(first.deletingLastPathComponent().path)")
                        .font(.caption).foregroundStyle(.green)
                }
            }
            Text("Exposure reflects what apps declare in their bundles, not what has been granted on any Mac.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private func color(for severity: ProfileLintSeverity) -> Color {
        switch severity {
        case .error: return .red
        case .warning: return .orange
        case .info: return .blue
        }
    }

    private func chooseDirectoryAndExport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.export(to: url)
    }
}
