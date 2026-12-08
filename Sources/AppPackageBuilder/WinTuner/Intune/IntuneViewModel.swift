import Foundation
import SwiftUI

/// A destructive/outward-facing action awaiting the user's explicit OK.
enum IntuneAction: Equatable, Identifiable {
    case update(IntuneApp)
    case upload(packageId: String, version: String)

    var id: String {
        switch self {
        case .update(let app): return "update-\(app.graphId)"
        case .upload(let id, let v): return "upload-\(id)-\(v)"
        }
    }
}

@MainActor
final class IntuneViewModel: ObservableObject {

    enum Connection: Equatable {
        case disconnected
        case connecting
        case connected(String)
    }

    // Connection inputs. The secret lives in memory only: never persisted,
    // logged, or placed in argv/environment.
    // Non-secret settings are remembered between launches (UserDefaults) so the
    // connection can be set up once, later, and reused. The secret never is.
    @Published var mode: IntuneConnectMode = .interactive { didSet { persist() } }
    @Published var username = "" { didSet { persist() } }
    @Published var tenantId = "" { didSet { persist() } }
    @Published var clientId = "" { didSet { persist() } }
    @Published var clientSecret = ""

    @Published private(set) var connection: Connection = .disconnected
    @Published private(set) var apps: [IntuneApp] = []
    @Published var updatesOnly = true
    @Published var nameFilter = ""
    @Published private(set) var isBusy = false
    @Published private(set) var busyTitle = ""
    @Published private(set) var logLines: [String] = []
    @Published var errorMessage: String?
    @Published var pendingAction: IntuneAction?

    // "Upload an already packaged app" inputs.
    @Published var uploadPackageId = ""
    @Published var uploadVersion = ""
    @Published var packagesRoot = "~/Desktop/Packages/Windows" { didSet { persist() } }

    static let defaultsPrefix = "intune."
    private let defaults: UserDefaults
    private var isLoading = true
    private let session: IntuneSessioning
    private let manifestService: WinGetManifestService
    private let commandRunner: WinTunerCommandRunning

    init(
        session: IntuneSessioning = IntuneSessionService(),
        manifestService: WinGetManifestService = .init(),
        commandRunner: WinTunerCommandRunning = WinTunerCommandRunner(),
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.session = session
        self.manifestService = manifestService
        self.commandRunner = commandRunner
        let k = Self.defaultsPrefix
        mode = IntuneConnectMode(rawValue: defaults.string(forKey: k + "mode") ?? "") ?? .interactive
        username = defaults.string(forKey: k + "username") ?? ""
        tenantId = defaults.string(forKey: k + "tenantId") ?? ""
        clientId = defaults.string(forKey: k + "clientId") ?? ""
        if let root = defaults.string(forKey: k + "packagesRoot"), !root.isEmpty { packagesRoot = root }
        isLoading = false
    }

    /// True when nothing has been configured yet (first run / "set up later").
    var isUnconfigured: Bool {
        username.trimmed.isEmpty && tenantId.trimmed.isEmpty && clientId.trimmed.isEmpty
    }

    /// Forget saved connection settings (the secret is never stored).
    func resetSavedSettings() {
        let k = Self.defaultsPrefix
        for key in ["mode", "username", "tenantId", "clientId", "packagesRoot"] { defaults.removeObject(forKey: k + key) }
        mode = .interactive; username = ""; tenantId = ""; clientId = ""; clientSecret = ""
        packagesRoot = "~/Desktop/Packages/Windows"
    }

    private func persist() {
        guard !isLoading else { return }
        let k = Self.defaultsPrefix
        defaults.set(mode.rawValue, forKey: k + "mode")
        defaults.set(username, forKey: k + "username")
        defaults.set(tenantId, forKey: k + "tenantId")
        defaults.set(clientId, forKey: k + "clientId")
        defaults.set(packagesRoot, forKey: k + "packagesRoot")
    }

    var isConnected: Bool { if case .connected = connection { return true } else { return false } }

    var canConnect: Bool {
        guard !isBusy else { return false }
        switch mode {
        case .interactive: return !username.trimmed.isEmpty
        case .secret: return !clientId.trimmed.isEmpty && !clientSecret.isEmpty && !tenantId.trimmed.isEmpty
        }
    }

    /// Where a confirmation dialog should say the change will land.
    var tenantLabel: String {
        if case .connected(let label) = connection { return label }
        return "(not connected)"
    }

    var rootFolderPath: String { (packagesRoot as NSString).expandingTildeInPath }

    func clearLog() { logLines = [] }

    private func log(_ line: String) { logLines.append(line) }

    private func send(_ op: String, _ args: [String: Any]) async throws -> Data {
        try await session.request(op: op, args: args) { [weak self] line in
            Task { @MainActor in self?.log(line) }
        }
    }

    // MARK: Connection

    func connect() {
        guard canConnect else { return }
        errorMessage = nil
        connection = .connecting
        isBusy = true
        busyTitle = "Signing in"
        var args: [String: Any] = ["mode": mode.rawValue]
        if !tenantId.trimmed.isEmpty { args["tenantId"] = tenantId.trimmed }
        let label: String
        switch mode {
        case .interactive:
            args["username"] = username.trimmed
            label = tenantId.trimmed.isEmpty ? username.trimmed : "\(username.trimmed) (tenant \(tenantId.trimmed))"
        case .secret:
            args["clientId"] = clientId.trimmed
            args["clientSecret"] = clientSecret
            label = "tenant \(tenantId.trimmed) (app \(clientId.trimmed))"
        }
        Task {
            do {
                _ = try await send("connect", args)
                connection = .connected(label)
                log("[ok] Connected: \(label)")
                isBusy = false
                refresh()
            } catch {
                connection = .disconnected
                errorMessage = error.localizedDescription
                isBusy = false
            }
            clientSecret = ""   // never keep the secret longer than the sign-in
        }
    }

    func disconnect() {
        session.stop()
        connection = .disconnected
        apps = []
        pendingAction = nil
        clientSecret = ""
        log("[info] Disconnected.")
    }

    // MARK: Listing

    func refresh() {
        guard isConnected, !isBusy else { return }
        errorMessage = nil
        isBusy = true
        busyTitle = "Loading apps"
        var args: [String: Any] = ["updatesOnly": updatesOnly]
        if !nameFilter.trimmed.isEmpty { args["nameContains"] = nameFilter.trimmed }
        Task {
            defer { isBusy = false }
            do {
                let data = try await send("listApps", args)
                struct Payload: Decodable { let apps: [IntuneApp] }
                apps = try JSONDecoder().decode(Payload.self, from: data).apps
                    .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                log("[ok] \(apps.count) app(s) found.")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Actions (always confirmed)

    func requestUpdate(_ app: IntuneApp) {
        guard isConnected, !isBusy, app.updateAvailable else { return }
        pendingAction = .update(app)
    }

    func requestUpload() {
        guard isConnected, !isBusy else { return }
        let id = uploadPackageId.trimmed, version = uploadVersion.trimmed
        guard WinGetManifestPath.isValidId(id) else {
            errorMessage = "\"\(id)\" is not a valid WinGet package ID (expected Publisher.Package)."
            return
        }
        guard !version.isEmpty, !version.contains("/"), !version.contains("..") else {
            errorMessage = "Enter the version folder to upload."
            return
        }
        let folder = URL(fileURLWithPath: rootFolderPath).appendingPathComponent(id).appendingPathComponent(version)
        guard FileManager.default.fileExists(atPath: folder.path) else {
            errorMessage = "No packaged app at \(folder.path). Package it first."
            return
        }
        errorMessage = nil
        pendingAction = .upload(packageId: id, version: version)
    }

    func cancelPending() { pendingAction = nil }

    func confirmPending() {
        guard let action = pendingAction, isConnected, !isBusy else { return }
        pendingAction = nil
        errorMessage = nil
        isBusy = true
        switch action {
        case .update(let app):
            busyTitle = "Updating \(app.name)"
            Task { await runUpdate(app) }
        case .upload(let id, let version):
            busyTitle = "Uploading \(id)"
            Task { await runUpload(packageId: id, version: version, graphId: nil) }
        }
    }

    /// Package the latest version locally, then upload it superseding the old app
    /// (keeping its assignments).
    private func runUpdate(_ app: IntuneApp) async {
        defer { isBusy = false }
        do {
            log("[1/3] Resolving \(app.packageId) \(app.latestVersion) from microsoft/winget-pkgs...")
            let manifest = try await manifestService.fetchInstallerManifest(
                packageId: app.packageId,
                version: app.latestVersion.isEmpty ? nil : app.latestVersion,
                architecture: app.packagingArchitecture,
                installerType: nil
            )
            var config = WinTunerPackageConfiguration.draft(packageId: app.packageId)
            config.version = manifest.version
            config.architecture = app.packagingArchitecture
            config.outputDirectory = packagesRoot
            config.context = app.context.lowercased() == "user" ? .user : .machine
            config.silentInstallerArguments = BootstrapperInstallerProfile.arguments(forPackageId: manifest.packageId)
                ?? manifest.silentInstallSwitches?.trimmed ?? ""
            try config.validateStrictFields()

            log("[2/3] Packaging \(manifest.packageId) \(manifest.version)...")
            let result = try await commandRunner.package(
                configuration: config,
                manifest: manifest,
                log: { [weak self] line in Task { @MainActor in self?.log(line) } },
                isCancelled: { false }
            )
            guard result.intuneWinCreated else {
                errorMessage = "Packaging did not produce an .intunewin; nothing was uploaded."
                return
            }
            await runUpload(packageId: manifest.packageId, version: manifest.version, graphId: app.graphId, step: "[3/3]")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runUpload(packageId: String, version: String, graphId: String?, step: String = "[1/1]") async {
        defer { isBusy = false }
        do {
            var args: [String: Any] = ["packageId": packageId, "version": version, "rootFolder": rootFolderPath]
            if let graphId { args["graphId"] = graphId }
            log("\(step) Uploading to \(tenantLabel)...")
            let data = try await send("deploy", args)
            let name = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["name"] as? String
            log("[ok] Uploaded \(name ?? packageId) \(version).")
            if graphId != nil {
                log("[info] The previous app was superseded and its assignments kept. Verify in the Intune portal.")
                isBusy = false
                refresh()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
