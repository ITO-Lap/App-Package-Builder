import SwiftUI

/// Paste a `winget install …` command and package it in one step, with a
/// live terminal showing each stage. Output goes to the default directory
/// (~/Desktop/Packages/Windows/<App>/).
struct QuickPackageCard: View {
    @ObservedObject var viewModel: WinTunerConfigurationViewModel

    var body: some View {
        SectionCard(title: "Package from WinGet Command") {
            Picker("Deployment mode", selection: $viewModel.deploymentMode) {
                ForEach(DeploymentMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(viewModel.updateInputsLocked)
            .accessibilityLabel("Deployment mode")

            Text(guidance)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                TextField(isUpdate ? "Microsoft.VisualStudio.Professional  (or: winget upgrade --id …)"
                                   : "winget install -e --id Microsoft.VisualStudio.Professional",
                          text: $viewModel.quickCommand)
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .disabled(viewModel.updateInputsLocked)
                    .onSubmit { viewModel.beginQuickAction() }
                    .accessibilityLabel("WinGet command")
            }
            .padding(10)
            .background(.background)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))

            if isUpdate {
                updateOptions
            } else {
                Toggle(isOn: $viewModel.quickPackageScriptMode) {
                    Text("WinGet script mode: package a script that runs winget on the PC (for installers that don't wrap well)")
                        .font(.caption)
                }
                .toggleStyle(.checkbox)
                .disabled(viewModel.isRunning)
            }

            HStack {
                if viewModel.isRunning {
                    Button("Cancel", role: .destructive) { viewModel.cancelPackaging() }
                    ProgressView().controlSize(.small)
                    Text(viewModel.quickStage ?? "Working…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button(isUpdate && viewModel.updateScriptMode ? "Prepare Update Package" : "Pull, Download & Package") { viewModel.beginQuickAction() }
                        .buttonStyle(.interactiveProminent)
                        .disabled(viewModel.quickCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.updatePlan != nil)
                }
                Spacer()
            }

            if let error = viewModel.quickError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let plan = viewModel.updatePlan {
                UpdateReviewPanel(plan: plan, spec: viewModel.updateSpec, isRunning: viewModel.isRunning,
                                  onBuild: { viewModel.confirmUpdateBuild() },
                                  onCancel: { viewModel.cancelUpdatePlan() })
            }

            TerminalConsoleView(
                lines: viewModel.liveLogLines,
                placeholder: "Backend progress will stream here once you run a command.",
                height: 220
            )
        }
    }

    private var isUpdate: Bool { viewModel.deploymentMode == .updateExisting }

    private var guidance: String {
        if isUpdate {
            return "Update Existing App: enter the exact WinGet package ID. A PowerShell script that runs winget upgrade on the PC is generated, reviewed by you, then wrapped into \(viewModel.configuration.outputDirectory)/<App>/Update-<Version>/<App>-Update-<Version>.intunewin."
        }
        return "Paste a winget command. The package is pulled from the WinGet manifests, the installer is downloaded, and an .intunewin is built in \(viewModel.configuration.outputDirectory)."
    }

    @ViewBuilder private var updateOptions: some View {
        Toggle(isOn: $viewModel.updateScriptMode) {
            Text("WinGet script mode (recommended for updates): the PC runs winget upgrade. Off: wrap the downloaded installer like a normal package.")
                .font(.caption)
        }
        .toggleStyle(.checkbox)
        .disabled(viewModel.updateInputsLocked)

        if viewModel.updateScriptMode {
            Toggle(isOn: $viewModel.updateInstallIfMissing) {
                Text("If app is missing, install it  (unchecked = update only; devices without the app are skipped)")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .disabled(viewModel.updateInputsLocked)

            HStack {
                TextField("Currently deployed version (optional)", text: $viewModel.updateCurrentVersion)
                TextField("Target version (blank = latest from WinGet)", text: $viewModel.updateTargetVersion)
            }
            .textFieldStyle(.roundedBorder)
            .disabled(viewModel.updateInputsLocked)
            HStack {
                TextField("Existing Intune app name / reference (optional, metadata only)", text: $viewModel.updateExistingIntuneApp)
                    .textFieldStyle(.roundedBorder)
                Stepper("Timeout: \(viewModel.updateTimeoutMinutes) min", value: $viewModel.updateTimeoutMinutes, in: 1...240, step: 5)
                    .font(.caption)
                    .fixedSize()
            }
            .disabled(viewModel.updateInputsLocked)
        }
    }
}

/// Review before building: everything the script will do, the commands to
/// enter in Intune, the detection recommendation and every warning.
struct UpdateReviewPanel: View {
    let plan: WinGetUpdateArtifacts
    let spec: WinGetUpdateSpec?
    let isRunning: Bool
    let onBuild: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Review update package").font(.headline)
            row("Deployment mode", "Update Existing App")
            row("Package type", (spec?.installIfMissing ?? true) ? "Install or update" : "Update only")
            row("WinGet package ID", spec?.packageId ?? "")
            row("Current → target", "\(nonEmpty(spec?.currentVersion, "not specified")) → \(nonEmpty(spec?.targetVersion, "latest (unresolved)"))")
            if let app = spec?.existingIntuneApp { row("Existing Intune app", app) }
            row("Behaviour", plan.wingetCommand)
            row("Install command", plan.installCommand)
            row("Uninstall command", plan.uninstallCommand + "  (no-op)")
            row("Detection (recommended)", plan.detectionRecommendation)
            row("SYSTEM context", "Resolves winget.exe by full path, 64-bit host, non-interactive, \(spec?.timeoutMinutes ?? 30) min timeout; exit 0 / 3010 / 1460 / other")
            row("Log on device", plan.logPath)
            row("Output", plan.intuneWinBaseName + ".intunewin")
            ForEach(plan.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
            }
            DisclosureGroup("Generated PowerShell script") {
                ScrollView { Text(plan.packageFiles.first?.content ?? "").font(.system(.caption2, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 180)
            }
            HStack {
                Button("Build .intunewin", action: onBuild).buttonStyle(.interactiveProminent).disabled(isRunning)
                Button("Cancel", role: .cancel, action: onCancel).disabled(isRunning)
                if isRunning { ProgressView().controlSize(.small) }
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func nonEmpty(_ s: String?, _ fallback: String) -> String { (s?.isEmpty ?? true) ? fallback : s! }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 170, alignment: .leading)
            Text(value).font(.caption.monospaced()).textSelection(.enabled)
            Spacer()
        }
    }
}
