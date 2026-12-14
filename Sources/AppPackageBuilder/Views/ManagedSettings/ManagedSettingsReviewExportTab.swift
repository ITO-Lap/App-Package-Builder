import SwiftUI
import AppKit

struct ManagedSettingsReviewExportTab: View {
    @ObservedObject var viewModel: ManagedSettingsViewModel
    @State private var showRawXML: Set<UUID> = []
    @State private var mdmTarget: MDMExportTarget = .jamfPro
    @StateObject private var signing = ProfileSigningViewModel()

    var body: some View {
        let payloads = viewModel.buildAllPayloads()
        let lintIssues = viewModel.lintCurrentProfile()
        let hasLintErrors = lintIssues.contains { $0.severity == .error }

        VStack(alignment: .leading, spacing: 16) {
            if !viewModel.pppcConflicts.isEmpty {
                SectionCard(title: "Conflicts Detected") {
                    ForEach(viewModel.pppcConflicts, id: \.service) { conflict in
                        Text("\(conflict.service.displayName) has conflicting decisions — macOS may apply the more restrictive setting. Resolve on the Privacy (PPPC) tab before exporting.")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
            }

            SectionCard(title: "Payload Summary") {
                if payloads.isEmpty {
                    Text("No settings configured yet. Visit the other tabs to configure PPPC, Notifications, App Updates, Extensions, Background Items, or Custom Preferences.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(payloads) { payload in
                        payloadRow(payload)
                    }
                }
            }

            SectionCard(title: "Profile Lint") {
                if payloads.isEmpty {
                    Text("Nothing to lint yet.").font(.caption).foregroundStyle(.secondary)
                } else if lintIssues.isEmpty {
                    Text("No issues found.").font(.caption).foregroundStyle(.green)
                } else {
                    ForEach(lintIssues) { issue in
                        lintRow(issue)
                    }
                }
            }

            SectionCard(title: "Export") {
                if let error = viewModel.lastExportError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if let url = viewModel.lastExportedURL {
                    Text("Exported to \(url.path)").font(.caption).foregroundStyle(.green)
                }
                HStack {
                    Button("Export Combined .mobileconfig…") {
                        chooseDirectoryAndExportCombined()
                    }
                    .buttonStyle(.interactiveProminent)
                    .disabled(payloads.isEmpty || !viewModel.pppcConflicts.isEmpty || hasLintErrors)

                    Button("Include in Endpoint Central Bundle Output") {
                        includeInBundleOutput()
                    }
                    .buttonStyle(.interactive)
                    .disabled(payloads.isEmpty || !viewModel.pppcConflicts.isEmpty || hasLintErrors)
                }
                HStack {
                    Picker("MDM", selection: $mdmTarget) {
                        ForEach(MDMExportTarget.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .frame(width: 260)
                    Button("Export for \(mdmTarget.rawValue)…") { chooseDirectoryAndExportMDM() }
                        .buttonStyle(.interactive)
                        .disabled(payloads.isEmpty || !viewModel.pppcConflicts.isEmpty || hasLintErrors)
                }
                if !viewModel.lastMDMExportURLs.isEmpty {
                    Text("Wrote \(viewModel.lastMDMExportURLs.count) files to \(viewModel.lastMDMExportURLs[0].deletingLastPathComponent().path)")
                        .font(.caption).foregroundStyle(.green)
                }
                Text("Profiles are written to disk for manual review and deployment — this tool never deploys a profile automatically.")
                    .font(.caption2).foregroundStyle(.secondary)
            }

            signingCard
        }
    }

    private var signingCard: some View {
        SectionCard(title: "Sign a Profile") {
            Text("Signs an exported .mobileconfig with a certificate already in your keychain. The original is left untouched and a -signed copy is written beside it. Whether your MDM accepts or requires a signed profile depends on the MDM and its certificate trust.")
                .font(.caption).foregroundStyle(.secondary)
            if signing.identities.isEmpty {
                Button("Find Signing Identities") { signing.loadIdentities() }.buttonStyle(.interactive)
            } else {
                Picker("Identity", selection: $signing.selectedIdentityID) {
                    ForEach(signing.identities) { Text($0.name).tag(Optional($0.id)) }
                }
                Button("Choose Profile and Sign…") { signing.chooseProfileAndSign() }
                    .buttonStyle(.interactiveProminent)
                    .disabled(signing.isWorking || signing.selectedIdentity == nil)
            }
            if let message = signing.message {
                Text(message).font(.caption).foregroundStyle(signing.messageIsError ? .red : .green)
                    .textSelection(.enabled)
            }
        }
    }

    private func payloadRow(_ payload: ManagedSettingsViewModel.GeneratedPayload) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(payload.name).font(.subheadline).bold()
                Spacer()
                switch payload.result {
                case .success: SettingStatusBadge(status: .supported)
                case .failure: SettingStatusBadge(status: .unsupported)
                }
                Button(showRawXML.contains(payload.id) ? "Hide XML" : "Show XML") {
                    if showRawXML.contains(payload.id) { showRawXML.remove(payload.id) }
                    else { showRawXML.insert(payload.id) }
                }
                .buttonStyle(.interactivePlain)
                .font(.caption)
                Button("Export…") { exportIndividual(payload) }
                    .buttonStyle(.interactivePlain)
                    .font(.caption)
                    .disabled((try? payload.result.get()) == nil)
            }
            switch payload.result {
            case .failure(let error):
                Text(error.localizedDescription).font(.caption).foregroundStyle(.red)
            case .success:
                EmptyView()
            }
            if showRawXML.contains(payload.id), let dict = try? payload.result.get(), let xml = xmlPreview(dict) {
                ScrollView {
                    Text(xml)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 200)
                .padding(6)
                .background(Color.black.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(10)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    }

    private func lintRow(_ issue: ProfileLintIssue) -> some View {
        let color: Color = {
            switch issue.severity {
            case .error: return .red
            case .warning: return .orange
            case .info: return .blue
            }
        }()
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(issue.message).font(.caption).bold()
                Spacer()
                Text(issue.severity.label)
                    .font(.caption2).bold()
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(color.opacity(0.15))
                    .foregroundStyle(color)
                    .clipShape(Capsule())
            }
            Text("Fix: \(issue.fix)").font(.caption2).foregroundStyle(.secondary)
        }
        .padding(8)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))
    }

    private func chooseDirectoryAndExportMDM() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.exportForMDM(mdmTarget, to: url)
    }

    private func xmlPreview(_ dict: [String: Any]) -> String? {
        guard let data = try? viewModel.generator.serializeToXML(dict) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func exportIndividual(_ payload: ManagedSettingsViewModel.GeneratedPayload) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.exportIndividualPayload(payload, to: url)
    }

    private func chooseDirectoryAndExportCombined() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.exportCombinedProfile(to: url)
    }

    private func includeInBundleOutput() {
        let baseDir = (try? PathValidator.canonicalize("~/Desktop/Packages")) ?? FileManager.default.temporaryDirectory
        let defaultDir = baseDir.appendingPathComponent(viewModel.appFolderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: defaultDir, withIntermediateDirectories: true)
        viewModel.exportCombinedProfile(to: defaultDir)
    }
}
