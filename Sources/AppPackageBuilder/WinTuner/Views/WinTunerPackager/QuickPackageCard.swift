import SwiftUI

/// Paste a `winget install …` command and package it in one step, with a
/// live terminal showing each stage. Output goes to the default directory
/// (~/Desktop/Packages/Windows/<App>/).
struct QuickPackageCard: View {
    @ObservedObject var viewModel: WinTunerConfigurationViewModel

    var body: some View {
        SectionCard(title: "Package from WinGet Command") {
            Text("Paste a winget command. The package is pulled from the WinGet manifests, the installer is downloaded, and an .intunewin is built in \(viewModel.configuration.outputDirectory).")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Image(systemName: "terminal").foregroundStyle(.secondary)
                TextField("winget install -e --id Microsoft.VisualStudio.Professional",
                          text: $viewModel.quickCommand)
                    .textFieldStyle(.plain)
                    .font(.system(.body, design: .monospaced))
                    .disabled(viewModel.isRunning)
                    .onSubmit { viewModel.beginQuickPackage() }
                    .accessibilityLabel("WinGet command")
            }
            .padding(10)
            .background(.background)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.separator))

            Toggle(isOn: $viewModel.quickPackageScriptMode) {
                Text("WinGet script mode: package a script that runs winget on the PC (for installers that don't wrap well)")
                    .font(.caption)
            }
            .toggleStyle(.checkbox)
            .disabled(viewModel.isRunning)

            HStack {
                if viewModel.isRunning {
                    Button("Cancel", role: .destructive) { viewModel.cancelPackaging() }
                    ProgressView().controlSize(.small)
                    Text(viewModel.quickStage ?? "Working…").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Pull, Download & Package") { viewModel.beginQuickPackage() }
                        .buttonStyle(.borderedProminent)
                        .disabled(viewModel.quickCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Spacer()
            }

            if let error = viewModel.quickError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            TerminalConsoleView(
                lines: viewModel.liveLogLines,
                placeholder: "Backend progress will stream here once you run a command.",
                height: 220
            )
        }
    }
}
