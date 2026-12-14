import SwiftUI
import AppKit

struct ManagedSettingsDriftTab: View {
    @ObservedObject var viewModel: ManagedSettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            baselineCard

            if let error = viewModel.driftError {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            if viewModel.driftComparedSnapshot != nil {
                resultsCard
            }
        }
    }

    // MARK: - Baseline

    private var baselineCard: some View {
        SectionCard(title: "Baseline") {
            if let baseline = viewModel.driftBaseline {
                VStack(alignment: .leading, spacing: 4) {
                    factRow("Saved", baseline.capturedAt.formatted(date: .abbreviated, time: .shortened))
                    factRow("Version", baseline.app.shortVersion ?? "unknown")
                    factRow("Team ID", baseline.app.teamIdentifier ?? "unsigned / no team")
                    factRow("PPPC Rules", "\(baseline.configuredPPPC.count)")
                    factRow("Approved Extensions", "\(baseline.approvedExtensionIdentifiers.count)")
                }
            } else {
                Text("No baseline saved for this application yet. Configure the other tabs, then save a baseline to compare future versions against.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Button("Save Current as Baseline") { viewModel.saveDriftBaseline() }
                    .buttonStyle(.interactiveProminent)
                Button("Re-scan Installed App") { viewModel.rescanInstalledApplication() }
                    .buttonStyle(.interactive)
                    .disabled(viewModel.driftBaseline == nil || viewModel.isScanningDrift)
                Button("Compare Updated App…") { viewModel.chooseUpdatedApplication() }
                    .buttonStyle(.interactive)
                    .disabled(viewModel.driftBaseline == nil || viewModel.isScanningDrift)
                if viewModel.isScanningDrift {
                    ProgressView().controlSize(.small)
                }
            }

            Text("A baseline records the app's identity and the settings configured on the other tabs when you save it. When the vendor ships an update, compare it to see what would stop working before you deploy it.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - Results

    private var resultsCard: some View {
        let breaking = viewModel.driftFindings.filter { $0.severity == .breaking }.count
        let warnings = viewModel.driftFindings.filter { $0.severity == .warning }.count
        let info = viewModel.driftFindings.filter { $0.severity == .info }.count

        return SectionCard(title: "Update Impact") {
            Text("\(breaking) breaking · \(warnings) warning · \(info) info")
                .font(.subheadline).bold()

            if viewModel.driftFindings.isEmpty {
                Text("No drift detected. Identity, privacy declarations, extensions and background items match the baseline.")
                    .font(.caption).foregroundStyle(.green)
            } else {
                ForEach(viewModel.driftFindings) { finding in
                    findingRow(finding)
                }
            }

            HStack {
                Button("Export Report…") { chooseDirectoryAndExportReport() }
                    .buttonStyle(.interactive)
                if let url = viewModel.lastDriftReportURL {
                    Text("Exported to \(url.path)").font(.caption).foregroundStyle(.green)
                }
            }
        }
    }

    private func findingRow(_ finding: DriftFinding) -> some View {
        VStack(alignment: .leading, spacing: 4) {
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
            Text("Recommendation: \(finding.recommendation)").font(.caption)
        }
        .padding(10)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    }

    // MARK: - Helpers

    private func color(for severity: DriftSeverity) -> Color {
        switch severity {
        case .breaking: return .red
        case .warning: return .orange
        case .info: return .blue
        }
    }

    private func factRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            Text(value).font(.caption).textSelection(.enabled)
        }
    }

    private func chooseDirectoryAndExportReport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.exportDriftReport(to: url)
    }
}
