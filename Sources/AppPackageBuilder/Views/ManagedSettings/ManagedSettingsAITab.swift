import SwiftUI

struct ManagedSettingsAITab: View {
    @ObservedObject var viewModel: ManagedSettingsViewModel
    @StateObject private var assistant = AIAssistantViewModel()
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            introCard
            settingsCard

            Picker("", selection: $assistant.mode) {
                ForEach(AIAssistantViewModel.Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let error = assistant.errorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            switch assistant.mode {
            case .recommend: recommendSection
            case .describe: describeSection
            case .troubleshoot: troubleshootSection
            case .updateImpact: updateImpactSection
            case .telemetry: telemetrySection
            case .audit: auditSection
            }
        }
        .onChange(of: assistant.mode) { _, mode in
            assistant.batch = nil
            assistant.driftSummary = nil
            assistant.outboundPreview = nil
            assistant.errorMessage = nil
            if mode == .audit { assistant.refreshAudit() }
        }
    }

    // MARK: - Intro and settings

    private var introCard: some View {
        SectionCard(title: "AI Assistant") {
            Text("Suggestions are never applied automatically. Each one shows its evidence and is checked against what a profile can actually do before you see it. Only app metadata and text you paste are sent, after redaction, and every request and decision is written to an audit log.")
                .font(.caption).foregroundStyle(.secondary)
            if !assistant.isReady {
                Text("Turn on AI and save an API key below to use Recommend, Describe a Change, and the Troubleshoot model. Device Telemetry and the Troubleshoot checks work without a key.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private var settingsCard: some View {
        SectionCard(title: "AI Settings") {
            DisclosureGroup("Key and model", isExpanded: $showSettings) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Enable AI features", isOn: $assistant.isEnabled)
                    TextField("Model", text: $assistant.model).textFieldStyle(.roundedBorder)
                    SecureField(assistant.hasSavedKey ? "API key saved. Enter a new one to replace it" : "API key", text: $assistant.apiKeyInput)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Save") { assistant.saveSettings() }.buttonStyle(.interactiveProminent)
                        if assistant.hasSavedKey {
                            Button("Remove Key") { assistant.removeKey() }.buttonStyle(.interactive)
                        }
                        if let message = assistant.settingsMessage {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("The key is stored in the macOS Keychain. Requests go to api.anthropic.com.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
        }
    }

    // MARK: - Recommend

    private var recommendSection: some View {
        SectionCard(title: "Evidence-Based Recommendations") {
            Text("Looks at what \(viewModel.appSignature?.appName ?? "the app") declares and proposes PPPC decisions.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Get Recommendations") { assistant.recommend(context: viewModel) }
                    .buttonStyle(.interactiveProminent)
                    .disabled(!assistant.isReady || assistant.isWorking)
                Button("Show What Will Be Sent") { assistant.showRecommendationPreview(context: viewModel) }
                    .buttonStyle(.interactive)
                if assistant.isWorking { ProgressView().controlSize(.small) }
            }
            previewView
            suggestionsView
        }
    }

    // MARK: - Describe

    private var describeSection: some View {
        SectionCard(title: "Describe a Change") {
            Text("For example: \"Deny camera and microphone, and let users approve screen recording.\" You review the translated changes before anything is applied.")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $assistant.requestText)
                .font(.body)
                .frame(minHeight: 70)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            HStack {
                Button("Translate") { assistant.applyRequest(context: viewModel) }
                    .buttonStyle(.interactiveProminent)
                    .disabled(!assistant.isReady || assistant.isWorking || assistant.requestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Show What Will Be Sent") { assistant.showRequestPreview(context: viewModel) }
                    .buttonStyle(.interactive)
                if assistant.isWorking { ProgressView().controlSize(.small) }
            }
            previewView
            suggestionsView
        }
    }

    // MARK: - Troubleshoot

    private var troubleshootSection: some View {
        SectionCard(title: "Troubleshooting Copilot") {
            Text("Describe the problem and, optionally, paste a tccd log excerpt. The checks below run on this Mac with no model. The model only explains them.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("e.g. Zoom can't share screen after update", text: $assistant.symptomText)
                .textFieldStyle(.roundedBorder)
            Text("Log excerpt (optional)").font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $assistant.logText)
                .font(.system(.caption, design: .monospaced))
                .frame(minHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            HStack {
                Button("Run Checks") { assistant.runChecks(context: viewModel) }
                    .buttonStyle(.interactive)
                    .disabled(assistant.symptomText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && assistant.logText.isEmpty)
                Button("Ask AI") { assistant.troubleshoot(context: viewModel) }
                    .buttonStyle(.interactiveProminent)
                    .disabled(!assistant.isReady || assistant.isWorking || assistant.symptomText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Show What Will Be Sent") { assistant.showTroubleshootingPreview(context: viewModel) }
                    .buttonStyle(.interactive)
                if assistant.isWorking { ProgressView().controlSize(.small) }
            }

            ForEach(assistant.troubleshootingFindings) { finding in
                infoBox(title: finding.title, detail: finding.detail)
            }
            previewView

            if let report = assistant.aiReport {
                Divider()
                Text("AI explanation").font(.subheadline).bold()
                if !report.summary.isEmpty { Text(report.summary).font(.caption) }
                ForEach(report.causes) { cause in
                    infoBox(title: "\(cause.cause) (model confidence \(Int(cause.confidence * 100))%)", detail: cause.evidence)
                }
                if !report.checks.isEmpty {
                    Text("Next checks").font(.caption).bold()
                    ForEach(report.checks, id: \.self) { Text("• \($0)").font(.caption) }
                }
            }
        }
    }

    // MARK: - Update impact

    private var updateImpactSection: some View {
        SectionCard(title: "Update Impact Summary") {
            Text("Run a comparison on the Drift & Updates tab first. The model then summarises those findings and orders the actions. It adds no findings of its own and changes nothing.")
                .font(.caption).foregroundStyle(.secondary)
            if viewModel.driftFindings.isEmpty {
                Text("No drift findings yet. Save a baseline and compare a newer version of the app on the Drift & Updates tab.")
                    .font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Summarize Findings") { assistant.summarizeDrift(context: viewModel) }
                    .buttonStyle(.interactiveProminent)
                    .disabled(!assistant.isReady || assistant.isWorking || viewModel.driftFindings.isEmpty)
                Button("Show What Will Be Sent") { assistant.showDriftPreview(context: viewModel) }
                    .buttonStyle(.interactive)
                    .disabled(viewModel.driftFindings.isEmpty)
                if assistant.isWorking { ProgressView().controlSize(.small) }
            }
            previewView
            if let summary = assistant.driftSummary {
                Divider()
                if !summary.summary.isEmpty { Text(summary.summary).font(.caption) }
                ForEach(Array(summary.actions.enumerated()), id: \.offset) { index, action in
                    Text("\(index + 1). \(action)").font(.caption)
                }
            }
        }
    }

    // MARK: - Telemetry

    private var telemetrySection: some View {
        SectionCard(title: "Device Telemetry") {
            Text("Import exported `tccd` logs, one file per device, to see where users are being prompted. Only counts are kept; device file names are hashed and the log text is discarded. The parser reads common macOS log layouts and skips lines it cannot read.")
                .font(.caption).foregroundStyle(.secondary)
            Text("To export on a Mac: log show --last 7d --predicate 'subsystem == \"com.apple.TCC\"' > device.log")
                .font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
            Button("Import Log Files…") { assistant.chooseTelemetryFiles(context: viewModel) }
                .buttonStyle(.interactiveProminent)

            if let telemetry = assistant.telemetry {
                Text("\(telemetry.devicesImported) device(s) imported.").font(.caption).foregroundStyle(.secondary)
                if assistant.telemetryFindings.isEmpty {
                    Text("No prompts for \(viewModel.appSignature?.appName ?? "this app") were found.").font(.caption)
                }
                ForEach(assistant.telemetryFindings) { finding in
                    infoBox(title: finding.title, detail: finding.detail)
                }
                Button("Re-check Against Current Profile") { assistant.refreshTelemetryFindings(context: viewModel) }
                    .buttonStyle(.interactive)
            }
        }
    }

    // MARK: - Audit

    private var auditSection: some View {
        SectionCard(title: "AI Audit Log") {
            Text("Every AI request and every accept or reject. Prompts are stored only as a hash.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Refresh") { assistant.refreshAudit() }.buttonStyle(.interactive)
            if assistant.auditEvents.isEmpty {
                Text("No events yet.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(assistant.auditEvents.enumerated()), id: \.offset) { _, event in
                HStack(alignment: .top) {
                    Text(event.timestamp.formatted(date: .abbreviated, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                        .frame(width: 150, alignment: .leading)
                    Text(event.kind.rawValue).font(.caption2).bold().frame(width: 70, alignment: .leading)
                    Text("\(event.feature): \(event.detail)").font(.caption2)
                }
            }
        }
    }

    // MARK: - Shared pieces

    @ViewBuilder
    private var previewView: some View {
        if let preview = assistant.outboundPreview {
            DisclosureGroup("What is sent (\(preview.redactionTotal) item(s) redacted)") {
                Text(preview.text)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.background)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .font(.caption)
        }
    }

    @ViewBuilder
    private var suggestionsView: some View {
        if let batch = assistant.batch {
            if batch.suggestions.isEmpty && batch.rejected.isEmpty {
                Text("No changes suggested.").font(.caption).foregroundStyle(.secondary)
            }
            if !batch.suggestions.isEmpty {
                HStack {
                    Text("Suggestions (\(batch.suggestions.count))").font(.subheadline).bold()
                    Spacer()
                    Button("Accept All") { assistant.acceptAll(into: viewModel) }.buttonStyle(.interactive)
                }
            }
            ForEach(batch.suggestions) { suggestion in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("\(suggestion.service.displayName) → \(suggestion.decision.rawValue)").font(.subheadline).bold()
                        Spacer()
                        Text("model confidence \(Int(suggestion.confidence * 100))%").font(.caption2).foregroundStyle(.secondary)
                    }
                    if !suggestion.rationale.isEmpty { Text(suggestion.rationale).font(.caption) }
                    ForEach(suggestion.evidence, id: \.self) { Text("• \($0)").font(.caption2).foregroundStyle(.secondary) }
                    if let note = suggestion.policyNote { Text(note).font(.caption2).foregroundStyle(.orange) }
                    HStack {
                        Button("Accept") { assistant.accept(suggestion, into: viewModel) }.buttonStyle(.interactiveProminent)
                        Button("Reject") { assistant.reject(suggestion, context: viewModel) }.buttonStyle(.interactive)
                    }
                }
                .padding(10)
                .background(.background)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
            }
            if !batch.rejected.isEmpty {
                DisclosureGroup("Held back by policy (\(batch.rejected.count))") {
                    ForEach(batch.rejected) { item in
                        Text("\(item.summary): \(item.reason)").font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .font(.caption)
            }
        }
    }

    private func infoBox(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).bold()
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    }
}
