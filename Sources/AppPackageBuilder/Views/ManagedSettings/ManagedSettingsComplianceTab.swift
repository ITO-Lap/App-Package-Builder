import SwiftUI
import AppKit

struct ManagedSettingsComplianceTab: View {
    @ObservedObject var viewModel: ManagedSettingsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let report = viewModel.complianceReport() {
                summaryCard(report)
                itemsCard(report)
                exportCard
            } else {
                Text("Select an application first.").font(.caption).foregroundStyle(.secondary)
            }
            Text(ControlCatalog.disclaimer).font(.caption2).foregroundStyle(.secondary)
        }
    }

    // MARK: - Summary

    private func summaryCard(_ report: ComplianceReport) -> some View {
        SectionCard(title: "Risk Summary") {
            HStack(spacing: 8) {
                Text("Score \(report.score)").font(.title3).bold()
                riskBadge(report.rating)
            }
            Text("\(report.items.count) configured item(s). Denied permissions add no risk; silent allows add points by sensitivity.")
                .font(.caption).foregroundStyle(.secondary)
            if report.unjustifiedCount > 0 {
                Text("\(report.unjustifiedCount) silent high-risk grant(s) have no business justification yet.")
                    .font(.caption).bold().foregroundStyle(.orange)
            }
        }
    }

    // MARK: - Items

    private func itemsCard(_ report: ComplianceReport) -> some View {
        SectionCard(title: "Configured Items") {
            if report.items.isEmpty {
                Text("Nothing is configured yet. Set permissions, approve extensions or include background items on the other tabs.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(report.items) { item in
                    itemRow(item)
                }
            }
        }
    }

    private func itemRow(_ item: ComplianceItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.subject).font(.subheadline).bold()
                Text(item.category).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                riskBadge(item.risk)
            }
            Text("\(item.decision) · \(item.riskPoints) point(s)").font(.caption).bold()
            Text(item.rationale).font(.caption).foregroundStyle(.secondary)
            ForEach(item.evidence, id: \.self) { line in
                Text("Evidence: \(line)").font(.caption2).foregroundStyle(.secondary)
            }
            Text(item.controls.map { "\($0.framework) \($0.id)" }.joined(separator: " · "))
                .font(.caption2).foregroundStyle(.secondary)

            TextField(
                item.needsJustification ? "Business justification (required for a silent high-risk grant)" : "Business justification",
                text: justificationBinding(for: item),
                axis: .vertical
            )
            .lineLimit(1...4)
            .textFieldStyle(.roundedBorder)
        }
        .padding(10)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(item.needsJustification ? Color.orange : Color.secondary.opacity(0.3)))
    }

    private func justificationBinding(for item: ComplianceItem) -> Binding<String> {
        Binding(
            get: { viewModel.justifications[item.key] ?? "" },
            set: { viewModel.justifications[item.key] = $0 }
        )
    }

    // MARK: - Export

    private var exportCard: some View {
        SectionCard(title: "Audit Report") {
            HStack {
                Button("Export Report…") { chooseDirectoryAndExport() }
                    .buttonStyle(.interactiveProminent)
                if let url = viewModel.lastComplianceReportURL {
                    Text("Exported to \(url.path)").font(.caption).foregroundStyle(.green)
                }
            }
            if let error = viewModel.complianceError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            Text("Justifications are written only by you. The report marks any that are missing.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func chooseDirectoryAndExport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.exportComplianceReport(to: url)
    }

    // MARK: - Helpers

    private func riskBadge(_ risk: RiskLevel) -> some View {
        let color: Color = {
            switch risk {
            case .critical: return .red
            case .high: return .orange
            case .medium: return .yellow
            case .low: return .green
            }
        }()
        return Text(risk.label)
            .font(.caption2).bold()
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
