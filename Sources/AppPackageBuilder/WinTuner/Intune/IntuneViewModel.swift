import Foundation
import SwiftUI

/// A destructive/outward-facing action awaiting the user's explicit OK.
enum IntuneAction: Equatable, Identifiable {
    case update(IntuneApp)
    case upload(LocalPackage)

    var id: String {
        switch self {
        case .update(let app): return "update-\(app.graphId)"
        case .upload(let p): return "upload-\(p.id)"
        }
    }
}

/// A package this app already built, in WinTuner's layout
/// `<root>/<PackageId>/<Version>/` (identified by its `win32LobApp.json`).
struct LocalPackage: Identifiable, Equatable, Hashable {
    let packageId: String
    let version: String
    /// The WinTuner "root package folder" (parent of the PackageId folder).
    let root: String
    let modified: Date
    var id: String { "\(root)|\(packageId)|\(version)" }

    var folder: URL {
        URL(fileURLWithPath: root).appendingPathComponent(packageId).appendingPathComponent(version)
    }

    /// Finds packages up to four levels below `base`. Pure file-system scan.
    static func scan(base: String, fileManager: FileManager = .default) -> [LocalPackage] {
        let baseURL = URL(fileURLWithPath: (base as NSString).expandingTildeInPath).resolvingSymlinksInPath()
        guard let walker = fileManager.enumerator(
            at: baseURL, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var found: [LocalPackage] = []
        for case let url as URL in walker {
            let depth = walker.level   // 1 = direct child; immune to /private symlink differences
            if depth > 4 { walker.skipDescendants(); continue }
            guard url.lastPathComponent == "win32LobApp.json" else { continue }
            let versionDir = url.deletingLastPathComponent()
            let idDir = versionDir.deletingLastPathComponent()
            guard WinGetManifestPath.isValidId(idDir.lastPathComponent) else { continue }
            let date = (try? versionDir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            found.append(LocalPackage(packageId: idDir.lastPathComponent, version: versionDir.lastPathComponent,
                                      root: idDir.deletingLastPathComponent().path, modified: date))
        }
        return found.sorted { $0.modified > $1.modified }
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

    // "Upload a package built here": discovered by scanning `packagesRoot`.
    @Published private(set) var localPackages: [LocalPackage] = []
    @Published var selectedLocalPackageId: String?
    @Published var packagesRoot = "~/Desktop/Packages/Windows" { didSet { persist() } }

    static let defaultsPrefix = "intune."
    private let defaults: UserDefaults
    private var isLoading = true
    private let session: IntuneSessioning
    /// Returns whether a host name resolves via the system resolver. Injectable for tests.
    private let hostResolver: @Sendable (String) async -> Bool
    private let manifestService: WinGetManifestService
    private let commandRunner: WinTunerCommandRunning
    /// How long to wait for the user to finish signing in before giving up.
    private let signInTimeout: TimeInterval
    private enum SignInEnd { case cancelled, timedOut }
    private var signInEnd: SignInEnd?

    init(
        session: IntuneSessioning = IntuneSessionService(),
        manifestService: WinGetManifestService = .init(),
        commandRunner: WinTunerCommandRunning = WinTunerCommandRunner(),
        defaults: UserDefaults = .standard,
        signInTimeout: TimeInterval = 180,
        hostResolver: @escaping @Sendable (String) async -> Bool = IntuneViewModel.systemCanResolve
    ) {
        self.signInTimeout = signInTimeout
        self.hostResolver = hostResolver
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

    /// Resolves `host` with getaddrinfo, the same path PowerShell/.NET uses.
    static let systemCanResolve: @Sendable (String) async -> Bool = { host in
        await Task.detached {
            var hints = addrinfo(); hints.ai_socktype = SOCK_STREAM
            var res: UnsafeMutablePointer<addrinfo>?
            let rc = getaddrinfo(host, "443", &hints, &res)
            if let res { freeaddrinfo(res) }
            return rc == 0
        }.value
    }

    static let dnsHelp = "This Mac cannot resolve login.microsoftonline.com (a DNS problem on the current network, not a sign-in problem). Try: switch networks or connect/disconnect the VPN; set DNS to 1.1.1.1 and 8.8.8.8 (System Settings → Network → Wi-Fi → Details → DNS); then run `sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder` and press Connect again."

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

    var selectedLocalPackage: LocalPackage? { localPackages.first { $0.id == selectedLocalPackageId } }

    func scanLocalPackages() {
        localPackages = LocalPackage.scan(base: packagesRoot)
        if selectedLocalPackage == nil { selectedLocalPackageId = localPackages.first?.id }
    }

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
            if !clientId.trimmed.isEmpty { args["clientId"] = clientId.trimmed }
            label = tenantId.trimmed.isEmpty ? username.trimmed : "\(username.trimmed) (tenant \(tenantId.trimmed))"
        case .secret:
            args["clientId"] = clientId.trimmed
            args["clientSecret"] = clientSecret
            label = "tenant \(tenantId.trimmed) (app \(clientId.trimmed))"
        }
        signInEnd = nil
        Task {
            if !(await hostResolver("login.microsoftonline.com")) {
                connection = .disconnected
                errorMessage = Self.dnsHelp
                log("[error] DNS lookup for login.microsoftonline.com failed.")
                isBusy = false
                return
            }
            // Sign-in waits on a browser window the user may close or ignore;
            // stop the worker if it takes too long so the screen never hangs.
            let timeout = Task { [weak self, signInTimeout] in
                try await Task.sleep(nanoseconds: UInt64(signInTimeout * 1_000_000_000))
                self?.signInEnd = .timedOut
                self?.session.stop()
            }
            defer { timeout.cancel() }
            do {
                _ = try await send("connect", args)
                connection = .connected(label)
                log("[ok] Connected: \(label)")
                isBusy = false
                refresh()
            } catch {
                connection = .disconnected
                switch signInEnd {
                case .cancelled:
                    log("[info] Sign-in cancelled.")
                case .timedOut:
                    errorMessage = "Sign-in timed out after \(Int(signInTimeout)) seconds. Press Connect and finish signing in in the browser window that opens (check behind other windows)."
                    log("[error] Sign-in timed out.")
                case nil:
                    errorMessage = Self.friendlySignInError(error.localizedDescription)
                }
                isBusy = false
            }
            signInEnd = nil
            clientSecret = ""   // never keep the secret longer than the sign-in
        }
    }

    /// Abandons a sign-in that is waiting on the browser.
    func cancelSignIn() {
        guard connection == .connecting else { return }
        signInEnd = .cancelled
        session.stop()
    }

    /// Turns raw Azure AD / Graph errors into what the user should do next. The
    /// original text is kept after the explanation so nothing is hidden.
    static func friendlySignInError(_ raw: String) -> String {
        let lower = raw.lowercased()
        let advice: String?
        if lower.contains("aadsts65001") || lower.contains("admin consent") || lower.contains("consent_required") {
            advice = "Your organization has not approved this app yet. Ask a Global Administrator to grant admin consent, or enter your own app registration's Client ID and try again."
        } else if lower.contains("aadsts7000215") || lower.contains("aadsts7000222") || lower.contains("invalid_client") {
            advice = "The client secret is wrong or has expired. Create a new secret in the app registration and try again."
        } else if lower.contains("aadsts700016") {
            advice = "The Client ID was not found in this tenant. Check the Client ID and Tenant ID."
        } else if lower.contains("aadsts90002") || lower.contains("aadsts900023") || lower.contains("tenant") && lower.contains("not found") {
            advice = "The Tenant ID was not found. Check it, or leave it empty to use your account's tenant."
        } else if lower.contains("aadsts53003") || lower.contains("aadsts530003") || lower.contains("conditional access") {
            advice = "A Conditional Access policy blocked this sign-in (often a compliant-device or location rule). Ask your Intune/Entra administrator."
        } else if lower.contains("aadsts50076") || lower.contains("aadsts50079") || lower.contains("aadsts50158") {
            advice = "Multi-factor authentication is required. Press Connect and complete the MFA prompt in the browser."
        } else if lower.contains("aadsts50126") || lower.contains("aadsts50053") || lower.contains("aadsts50057") {
            advice = "The username or password was rejected, or the account is locked or disabled."
        } else if lower.contains("aadsts50020") || lower.contains("aadsts50034") {
            advice = "This account does not exist in the tenant. Check the work account and Tenant ID."
        } else if lower.contains("authorization_requestdenied") || lower.contains("insufficient privileges") || lower.contains("forbidden") || lower.contains("(403)") {
            advice = "Signed in, but this account lacks permission for Intune apps. It needs an Intune role (such as Application Manager) or the DeviceManagementApps.ReadWrite.All permission."
        } else if lower.contains("a task was canceled") || lower.contains("operation was canceled") || lower.contains("user canceled") || lower.contains("window was closed") {
            advice = "Sign-in was cancelled or the browser window was closed. Press Connect to try again."
        } else if lower.contains("pwsh") && lower.contains("not found") {
            advice = "PowerShell 7 was not found. Install it from the WinGet Packager screen first."
        } else {
            advice = nil
        }
        let detail = raw.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? raw
        let shortDetail = detail.count > 300 ? String(detail.prefix(300)) + "…" : detail
        guard let advice else { return raw }
        return "\(advice)\n\nDetails: \(shortDetail)"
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
        guard let package = selectedLocalPackage else {
            errorMessage = "Select a packaged app first. Package one on the WinGet Packager screen, then press Rescan."
            return
        }
        guard FileManager.default.fileExists(atPath: package.folder.path) else {
            errorMessage = "The folder \(package.folder.path) no longer exists. Press Rescan."
            return
        }
        errorMessage = nil
        pendingAction = .upload(package)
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
        case .upload(let package):
            busyTitle = "Uploading \(package.packageId)"
            Task { await runUpload(packageId: package.packageId, version: package.version, root: package.root, graphId: nil) }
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
            // Use the folder WinTuner actually wrote to: <root>/<PackageId>/<Version>/<file>.
            let root = result.outputFileURLs
                .first { $0.pathExtension.lowercased() == "intunewin" }
                .flatMap { url -> String? in
                    let idDir = url.deletingLastPathComponent().deletingLastPathComponent()
                    return idDir.lastPathComponent == manifest.packageId ? idDir.deletingLastPathComponent().path : nil
                }
            guard let root else {
                errorMessage = "Packaged, but the WinTuner package folder could not be located; nothing was uploaded. Use \"Upload a package built here\" after pressing Rescan."
                scanLocalPackages()
                return
            }
            await runUpload(packageId: manifest.packageId, version: manifest.version, root: root, graphId: app.graphId, step: "[3/3]")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runUpload(packageId: String, version: String, root: String, graphId: String?, step: String = "[1/1]") async {
        defer { isBusy = false }
        do {
            var args: [String: Any] = ["packageId": packageId, "version": version, "rootFolder": root]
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
