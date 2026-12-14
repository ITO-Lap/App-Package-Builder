import SwiftUI

/// Intune: three always-visible steps. Sign in, then either update an app that
/// is already deployed with WinTuner, or upload a package built here. Steps 2
/// and 3 are visible (but inactive) before sign-in so the screen shows what it
/// can do. Every upload needs an explicit confirmation naming tenant, app and version.
struct IntuneView: View {
    @ObservedObject var viewModel: IntuneViewModel

    var body: some View {
        content
            .errorAlert("Intune error", message: viewModel.errorMessage)
    }

    @ViewBuilder private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                stepCard(1, "Connect to Intune", "Sign in once; the session stays open while you use the app.") { connectionBody }
                stepCard(2, "Update apps already deployed with WinTuner",
                         "Finds Win32 apps in your tenant that have a newer WinGet version, packages the latest and uploads it. The old app is superseded and its assignments are kept.",
                         locked: !viewModel.isConnected) { appsBody }
                stepCard(3, "Upload a package built here",
                         "Pick an app you packaged on the WinGet Packager screen and create it in Intune.",
                         locked: !viewModel.isConnected) { uploadBody }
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
                TerminalConsoleView(lines: viewModel.logLines, placeholder: "Sign-in and upload progress appears here…", height: 200)
            }
            .padding(20)
        }
        .onAppear { viewModel.scanLocalPackages() }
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

    // MARK: Layout

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Intune").font(.title2.bold())
            Text("Update apps already deployed with WinTuner, or upload a package built here. Nothing is uploaded without your confirmation.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func stepCard<Content: View>(_ number: Int, _ title: String, _ subtitle: String,
                                         locked: Bool = false, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text("\(number)")
                    .font(.headline).foregroundStyle(.white)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(locked ? Color.gray : Color.accentColor))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if locked { Label("Connect first", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary) }
            }
            content()
                .disabled(locked)
                .opacity(locked ? 0.45 : 1)
        }
        .padding(14)
        .background(.background)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator))
    }

    // MARK: Step 1

    @ViewBuilder private var connectionBody: some View {
        switch viewModel.connection {
        case .connected(let label):
            HStack {
                Label("Connected: \(label)", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
                Spacer()
                Button("Disconnect") { viewModel.disconnect() }
            }
        default:
            VStack(alignment: .leading, spacing: 10) {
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
                    TextField("Your own app (client) ID (optional; use if admin consent is blocked)", text: $viewModel.clientId)
                case .secret:
                    TextField("Tenant ID", text: $viewModel.tenantId)
                    TextField("Client (application) ID", text: $viewModel.clientId)
                    SecureField("Client secret (kept in memory only)", text: $viewModel.clientSecret)
                }
                HStack {
                    Button("Connect") { viewModel.connect() }
                        .buttonStyle(.interactiveProminent)
                        .disabled(!viewModel.canConnect)
                    if viewModel.connection == .connecting {
                        ProgressView().controlSize(.small)
                        Text("Finish signing in in the browser window…").font(.caption).foregroundStyle(.secondary)
                        Button("Cancel") { viewModel.cancelSignIn() }
                    }
                    Spacer()
                    Button("Clear saved settings") { viewModel.resetSavedSettings() }
                        .buttonStyle(.link).disabled(viewModel.isUnconfigured)
                }
            }
            .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: Step 2

    @ViewBuilder private var appsBody: some View {
        HStack {
            TextField("Name contains…", text: $viewModel.nameFilter)
                .textFieldStyle(.roundedBorder)
                .onSubmit { viewModel.refresh() }
            Toggle("Updates only", isOn: $viewModel.updatesOnly)
            Button("Scan Intune") { viewModel.refresh() }.disabled(viewModel.isBusy)
            if viewModel.isBusy { ProgressView().controlSize(.small); Text(viewModel.busyTitle).font(.caption) }
        }
        if viewModel.apps.isEmpty {
            Text("No apps loaded yet. Press Scan Intune to look for updates.").foregroundStyle(.secondary).font(.callout)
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

    // MARK: Step 3

    @ViewBuilder private var uploadBody: some View {
        HStack {
            TextField("Packages folder", text: $viewModel.packagesRoot)
                .textFieldStyle(.roundedBorder)
                .onSubmit { viewModel.scanLocalPackages() }
            Button("Rescan") { viewModel.scanLocalPackages() }
        }
        if viewModel.localPackages.isEmpty {
            Text("No packaged apps found in this folder. Build one on the WinGet Packager screen (normal or script mode), then press Rescan.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Picker("Package", selection: $viewModel.selectedLocalPackageId) {
                ForEach(viewModel.localPackages) { p in
                    Text("\(p.packageId)  \(p.version)").tag(Optional(p.id))
                }
            }
            if let p = viewModel.selectedLocalPackage {
                Text(p.folder.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        Text("Update packages made in \"Update Existing App\" mode are not WinTuner apps; import their .intunewin in the Intune portal (commands are on the Results screen).")
            .font(.caption).foregroundStyle(.secondary)
        Button("Upload…") { viewModel.requestUpload() }
            .disabled(viewModel.isBusy || viewModel.selectedLocalPackage == nil)
    }

    // MARK: Confirmation

    private var confirmTitle: String {
        switch viewModel.pendingAction {
        case .update(let app): return "Update \(app.name) in Intune?"
        case .upload(let p): return "Upload \(p.packageId) \(p.version) to Intune?"
        case nil: return ""
        }
    }

    private var confirmMessage: String {
        switch viewModel.pendingAction {
        case .update(let app):
            return "Tenant: \(viewModel.tenantLabel)\nThis packages \(app.packageId) \(app.latestVersion), uploads it as a new app, supersedes the current \(app.currentVersion) and keeps its assignments."
        case .upload(let p):
            return "Tenant: \(viewModel.tenantLabel)\nThis creates a new Win32 app for \(p.packageId) \(p.version) from \(p.folder.path)."
        case nil: return ""
        }
    }
}
