import SwiftUI

/// Intune: sign in, find WinTuner-managed apps with updates, update them from
/// a fresh WinGet package, or upload an already packaged app. Every upload
/// needs an explicit confirmation naming the tenant, app and version.
struct IntuneView: View {
    @ObservedObject var viewModel: IntuneViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                connectionCard
                if viewModel.isConnected {
                    appsCard
                    uploadCard
                }
                if let error = viewModel.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
                HStack {
                    Text("Session log").font(.headline)
                    Spacer()
                    Button("Clear") { viewModel.clearLog() }.buttonStyle(.link)
                }
                TerminalConsoleView(lines: viewModel.logLines, placeholder: "Sign-in and upload progress appears here…", height: 220)
            }
            .padding(20)
        }
        .confirmationDialog(
            confirmTitle,
            isPresented: Binding(get: { viewModel.pendingAction != nil }, set: { if !$0 { viewModel.cancelPending() } }),
            titleVisibility: .visible
        ) {
            Button("Upload to Intune", role: .destructive) { viewModel.confirmPending() }
            Button("Cancel", role: .cancel) { viewModel.cancelPending() }
        } message: {
            Text(confirmMessage)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Intune").font(.title2.bold())
            Text("Update apps already deployed with WinTuner, or upload a package built here. Nothing is uploaded without your confirmation.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var connectionCard: some View {
        GroupBox("Connection") {
            VStack(alignment: .leading, spacing: 10) {
                switch viewModel.connection {
                case .connected(let label):
                    HStack {
                        Label("Connected: \(label)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                        Spacer()
                        Button("Disconnect") { viewModel.disconnect() }
                    }
                default:
                    if viewModel.isUnconfigured {
                        Text("Not set up yet. Fill these in now or later: tenant and client IDs are remembered on this Mac; the client secret never is.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Method", selection: $viewModel.mode) {
                        ForEach(IntuneConnectMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    switch viewModel.mode {
                    case .interactive:
                        TextField("Work account (user@company.com)", text: $viewModel.username)
                        TextField("Tenant ID (optional)", text: $viewModel.tenantId)
                    case .secret:
                        TextField("Tenant ID", text: $viewModel.tenantId)
                        TextField("Client (application) ID", text: $viewModel.clientId)
                        SecureField("Client secret (kept in memory only)", text: $viewModel.clientSecret)
                    }
                    HStack {
                        Button("Connect") { viewModel.connect() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!viewModel.canConnect)
                        if viewModel.connection == .connecting { ProgressView().controlSize(.small) }
                        Spacer()
                        Button("Clear saved settings") { viewModel.resetSavedSettings() }
                            .buttonStyle(.link).disabled(viewModel.isUnconfigured)
                    }
                }
            }
            .textFieldStyle(.roundedBorder)
            .padding(6)
        }
    }

    private var appsCard: some View {
        GroupBox("WinTuner apps in Intune") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Name contains…", text: $viewModel.nameFilter)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { viewModel.refresh() }
                    Toggle("Updates only", isOn: $viewModel.updatesOnly)
                    Button("Refresh") { viewModel.refresh() }.disabled(viewModel.isBusy)
                    if viewModel.isBusy { ProgressView().controlSize(.small); Text(viewModel.busyTitle).font(.caption) }
                }
                if viewModel.apps.isEmpty {
                    Text("No apps loaded. Press Refresh.").foregroundStyle(.secondary).font(.callout)
                }
                ForEach(viewModel.apps) { app in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.body.weight(.medium))
                            Text("\(app.packageId) · \(app.currentVersion)\(app.updateAvailable ? " → \(app.latestVersion)" : " (up to date)") · \(app.architecture)\(app.assigned ? " · assigned" : "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Update") { viewModel.requestUpdate(app) }
                            .disabled(!app.updateAvailable || viewModel.isBusy)
                    }
                    Divider()
                }
            }
            .padding(6)
        }
    }

    private var uploadCard: some View {
        GroupBox("Upload an already packaged app") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Uses <packages folder>/<PackageId>/<Version>, the layout this app produces.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("Package ID (Publisher.Package)", text: $viewModel.uploadPackageId)
                    TextField("Version", text: $viewModel.uploadVersion).frame(width: 140)
                }
                TextField("Packages folder", text: $viewModel.packagesRoot)
                Button("Upload…") { viewModel.requestUpload() }.disabled(viewModel.isBusy)
            }
            .textFieldStyle(.roundedBorder)
            .padding(6)
        }
    }

    private var confirmTitle: String {
        switch viewModel.pendingAction {
        case .update(let app): return "Update \(app.name) in Intune?"
        case .upload(let id, let v): return "Upload \(id) \(v) to Intune?"
        case nil: return ""
        }
    }

    private var confirmMessage: String {
        switch viewModel.pendingAction {
        case .update(let app):
            return "Tenant: \(viewModel.tenantLabel)\nThis packages \(app.packageId) \(app.latestVersion), uploads it as a new app, supersedes the current \(app.currentVersion) and keeps its assignments."
        case .upload(let id, let v):
            return "Tenant: \(viewModel.tenantLabel)\nThis creates a new Win32 app for \(id) \(v) from \(viewModel.rootFolderPath)."
        case nil: return ""
        }
    }
}
