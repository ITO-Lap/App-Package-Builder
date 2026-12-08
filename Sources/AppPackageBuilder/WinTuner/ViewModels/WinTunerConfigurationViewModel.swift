import Foundation

/// The six phases of one WinGet Packager (Local) run, per the approved plan:
/// Search → Select (version/variant) → Configure → Review → Package → Results.
enum WinTunerPhase: Equatable {
    case search
    case select
    case configure
    case review
    case packaging
    case results
}

/// Owns the phase machine and all state for a single WinGet Packager (Local)
/// run, from a selected search result through to a packaging result.
/// Packaging is only ever started from `beginPackaging(log:)`, which the View
/// must gate behind an explicit user action (a "Package" button on the
/// Review screen) — nothing here auto-advances into packaging.
@MainActor
final class WinTunerConfigurationViewModel: ObservableObject {
    @Published var phase: WinTunerPhase = .search
    @Published var selectedPackage: WinGetManifestPackage?
    @Published var availableVersions: [String] = []
    @Published var selectedVersion: String?
    @Published var resolvedManifest: WinGetInstallerManifest?
    @Published var configuration: WinTunerPackageConfiguration = .draft(packageId: "")
    @Published var packageResult: WinTunerPackageResult?
    @Published var liveLogLines: [String] = []
    @Published var runError: String?
    @Published var isRunning = false
    @Published var isLoadingVersions = false
    @Published var isResolvingManifest = false
    @Published var loadVersionsError: String?
    @Published var resolveManifestError: String?
    @Published var installerBytes: Int64?
    @Published var acknowledgedUnverifiedCommand = false
    /// Quick-package (pasted winget command) state, shown on the Search screen.
    @Published var quickCommand: String = ""
    @Published var quickError: String?
    @Published var quickStage: String?
    /// Quick-package: package WinTuner's WinGet script instead of the installer.
    @Published var quickPackageScriptMode = false

    // Deployment mode (New Install vs Update Existing App) and its inputs.
    @Published var deploymentMode: DeploymentMode = .newInstall
    @Published var updateCurrentVersion = ""
    @Published var updateTargetVersion = ""
    @Published var updateExistingIntuneApp = ""
    @Published var updateInstallIfMissing = true
    /// Update packages default to a generated winget script; off = wrap the installer as before.
    @Published var updateScriptMode = true
    @Published var updateTimeoutMinutes = 30
    /// Pending review: nothing is built until the user confirms it.
    @Published var updatePlan: WinGetUpdateArtifacts?
    @Published var updateSpec: WinGetUpdateSpec?
    /// Set after a successful update build, for the Results screen.
    @Published var completedUpdate: WinGetUpdateArtifacts?

    let manifestService: WinGetManifestService
    let commandRunner: WinTunerCommandRunning
    var packagingTask: Task<Void, Never>?
    var isCancelRequested = false
    /// The last silent-arguments value this view model filled in itself, so a
    /// re-resolve (new version/architecture) can refresh it without
    /// overwriting anything the user typed.
    private var autoFilledSilentArguments = ""

    init(
        manifestService: WinGetManifestService = .init(),
        commandRunner: WinTunerCommandRunning = WinTunerCommandRunner()
    ) {
        self.manifestService = manifestService
        self.commandRunner = commandRunner
    }

    /// Moves from Search to Select once the user has chosen a search result.
    func selectPackage(_ package: WinGetManifestPackage) {
        selectedPackage = package
        availableVersions = []
        selectedVersion = nil
        resolvedManifest = nil
        configuration = .draft(packageId: package.id)
        configuration.version = package.latestVersion
        phase = .select
        Task { await loadVersions() }
    }

    func loadVersions() async {
        guard let selectedPackage else { return }
        isLoadingVersions = true
        loadVersionsError = nil
        defer { isLoadingVersions = false }
        do {
            let versions = try await manifestService.availableVersions(for: selectedPackage.id)
            availableVersions = versions
        } catch {
            loadVersionsError = error.localizedDescription
        }
    }

    /// Resolves the installer manifest for `version` and advances to
    /// Configure on success. Never starts a download or packaging run —
    /// that only ever happens from `beginPackaging(log:)`.
    func resolveManifest(version: String) async {
        guard let selectedPackage else { return }
        selectedVersion = version
        isResolvingManifest = true
        resolveManifestError = nil
        defer { isResolvingManifest = false }
        do {
            let manifest = try await manifestService.fetchInstallerManifest(
                packageId: selectedPackage.id,
                version: version,
                architecture: configuration.architecture,
                installerType: configuration.installerType.explicitType
            )
            resolvedManifest = manifest
            configuration.version = manifest.version
            prefillSilentArguments(from: manifest)
            phase = .configure
        } catch {
            resolveManifestError = error.localizedDescription
        }
    }

    /// Pre-populates "Silent Installer Arguments" from the manifest's
    /// `InstallerSwitches` (Silent, else SilentWithProgress). Leaves the field
    /// alone if the user has edited it.
    private func prefillSilentArguments(from manifest: WinGetInstallerManifest) {
        let current = configuration.silentInstallerArguments
        guard current.isEmpty || current == autoFilledSilentArguments else { return }
        let value = manifest.silentInstallSwitches?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        configuration.silentInstallerArguments = value
        autoFilledSilentArguments = value
    }

    var preflight: WinTunerPreflight? {
        guard let manifest = resolvedManifest else { return nil }
        return .evaluate(manifest: manifest, configuration: configuration, installerBytes: installerBytes)
    }

    /// Whether packaging may start: no blocking check, and any unconfirmed
    /// EXE command has been explicitly acknowledged.
    var canBeginPackaging: Bool {
        guard let preflight, !isRunning else { return false }
        return !preflight.hasBlocking && (!preflight.needsAcknowledgement || acknowledgedUnverifiedCommand)
    }

    /// Reads the installer size with a HEAD request (no download).
    func loadInstallerSize() async {
        installerBytes = nil
        guard let url = resolvedManifest?.installerURL else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        if let (_, response) = try? await URLSession.shared.data(for: request),
           response.expectedContentLength > 0 {
            installerBytes = response.expectedContentLength
        }
    }

    /// Advances from Configure to Review. A plain phase transition — no
    /// network or process work happens here.
    func proceedToReview() {
        guard resolvedManifest != nil else { return }
        acknowledgedUnverifiedCommand = false
        phase = .review
        Task { await loadInstallerSize() }
    }

    /// Starts the actual packaging run. Must only ever be invoked from an
    /// explicit "Package" button press on the Review screen — never
    /// automatically from `resolveManifest(version:)` or
    /// `proceedToReview()`.
    func beginPackaging(log: @escaping @Sendable (String) -> Void = { _ in }) async {
        guard let manifest = resolvedManifest else { return }
        do {
            try configuration.validateStrictFields()
        } catch {
            runError = error.localizedDescription
            return
        }

        isCancelRequested = false
        isRunning = true
        runError = nil
        liveLogLines.removeAll()
        phase = .packaging

        packagingTask = Task { [weak self, commandRunner, configuration, manifest] in
            guard let self else { return }
            do {
                let result = try await commandRunner.package(
                    configuration: configuration,
                    manifest: manifest,
                    log: { [weak self] line in
                        Task { @MainActor in
                            self?.liveLogLines.append(line)
                            log(line)
                        }
                    },
                    isCancelled: { [weak self] in
                        self?.isCancelRequested ?? false
                    }
                )
                await MainActor.run {
                    self.isRunning = false
                    self.packageResult = result
                    self.phase = .results
                }
            } catch is CancellationError {
                await MainActor.run {
                    self.isRunning = false
                    self.runError = "Packaging was cancelled."
                    // Stay on the packaging phase (not results) so the
                    // failure is visible and retryable — never fabricate a
                    // success transition.
                }
            } catch {
                await MainActor.run {
                    self.isRunning = false
                    self.runError = error.localizedDescription
                    // Stay put; do not silently move to `.results` with a
                    // fake success.
                }
            }
        }
    }

    /// One-shot "pull → download → package" for a pasted winget command.
    /// Runs entirely from an explicit button press on the Search screen,
    /// streams every stage into `liveLogLines` (the on-screen terminal), and
    /// writes to the default output directory. On success it jumps to
    /// Results; on failure it stays put with `quickError` set.
    func beginQuickPackage() {
        guard !isRunning else { return }
        let parsed: ParsedWinGetCommand
        do {
            parsed = try WinGetCommandParser.parse(quickCommand)
        } catch {
            quickError = error.localizedDescription
            return
        }

        quickError = nil
        runError = nil
        liveLogLines = ["$ \(quickCommand.trimmingCharacters(in: .whitespacesAndNewlines))"]
        isCancelRequested = false
        isRunning = true

        packagingTask = Task { [weak self, manifestService, commandRunner] in
            guard let self else { return }
            func log(_ line: String) async {
                await MainActor.run { self.liveLogLines.append(line) }
            }
            do {
                var config = WinTunerPackageConfiguration.draft(packageId: parsed.packageId)
                config.packageScriptMode = quickPackageScriptMode
                if let a = parsed.architecture { config.architecture = a }
                if let s = parsed.scope { config.context = s }
                if let l = parsed.locale { config.locale = l }
                if let t = parsed.installerType {
                    config.installerType = WinTunerInstallerTypeChoice.allCases.first { $0.explicitType == t } ?? .auto
                }
                if !parsed.ignoredFlags.isEmpty {
                    await log("[info] Ignoring flags with no effect on packaging: \(parsed.ignoredFlags.joined(separator: " "))")
                }

                await MainActor.run { self.quickStage = "Resolving manifest" }
                await log("[1/3] Resolving \(parsed.packageId) \(parsed.version.map { "v\($0)" } ?? "(latest)") from microsoft/winget-pkgs…")
                let manifest = try await manifestService.fetchInstallerManifest(
                    packageId: parsed.packageId,
                    version: parsed.version,
                    architecture: config.architecture,
                    installerType: config.installerType.explicitType
                )
                try Task.checkCancellation()
                config.version = manifest.version
                // Honor what the package actually ships when the command didn't pin it.
                if parsed.architecture == nil { config.architecture = manifest.architecture }
                if parsed.scope == nil, let scope = manifest.scope { config.context = scope }
                if manifest.rawInstallerType.map({ ["zip", "portable", "msstore", "pwa"].contains($0.lowercased()) }) == true {
                    await log("[warn] Installer type \"\(manifest.rawInstallerType ?? "")\" is not a standard MSI/EXE/MSIX; packaging may need manual review.")
                }
                if config.packageScriptMode {
                    config.silentInstallerArguments = ""
                    await log("[info] WinGet script mode: the package runs `winget install` on the PC at install time; the PC needs winget and internet access.")
                    if BootstrapperInstallerProfile.isVisualStudio(manifest.packageId) {
                        await log("[warn] winget's own silent switch installs only the Visual Studio core editor (no workloads). Use the offline kit or normal mode for a workload-complete install.")
                    }
                } else if let override = parsed.installerArguments {
                    config.silentInstallerArguments = override
                } else if let profile = BootstrapperInstallerProfile.arguments(forPackageId: manifest.packageId) {
                    config.silentInstallerArguments = profile
                    await log("[warn] \(manifest.packageId) is a bootstrapper: the manifest's own silent switch (\(manifest.silentInstallSwitches ?? "none")) installs only the core editor.")
                    await log("      Using: \(profile)")
                    await log("      Workloads download from Microsoft at install time (needs internet on the target PC). Add --override \"--quiet --wait --norestart --add <workload-id>\" to choose your own.")
                } else {
                    config.silentInstallerArguments = manifest.silentInstallSwitches?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                }
                try config.validateStrictFields()
                await log("      → \(manifest.expectedOutputName ?? manifest.packageId) \(manifest.version) [\(manifest.architecture.scriptValue), \(manifest.installerType.scriptValue)]")
                await log("      → \(manifest.installerURL.absoluteString)")
                if manifest.sha256?.isEmpty ?? true { await log("[warn] Manifest has no SHA-256; the installer cannot be hash-verified.") }

                await MainActor.run {
                    self.selectedPackage = WinGetManifestPackage(
                        id: manifest.packageId,
                        name: manifest.expectedOutputName ?? manifest.packageId,
                        publisher: WinGetManifestPath.splitPublisherAndPackage(id: manifest.packageId).publisher,
                        latestVersion: manifest.version,
                        source: "winget"
                    )
                    self.resolvedManifest = manifest
                    self.configuration = config
                    self.quickStage = "Downloading & packaging"
                }
                await log("[2/3] Downloading installer and building package → \(config.outputDirectory)")

                let packaged = try await commandRunner.package(
                    configuration: config,
                    manifest: manifest,
                    log: { line in Task { @MainActor in self.liveLogLines.append(line) } },
                    isCancelled: { [weak self] in self?.isCancelRequested ?? false }
                )
                // Offline kit for bootstrapper packages. Best-effort: a failure
                // here must never fail an otherwise-successful package.
                var kitURLs: [URL] = []
                let installerName = manifest.installerURL.lastPathComponent
                if let kit = OfflineKitGenerator.visualStudioKit(
                    packageId: manifest.packageId,
                    bootstrapperFileName: installerName,
                    workloads: BootstrapperInstallerProfile.defaultVisualStudioWorkloads
                ) {
                    let dir = URL(fileURLWithPath: WinTunerOutputNaming.applicationOutputDirectory(
                        baseDirectory: config.outputDirectory,
                        applicationName: manifest.expectedOutputName,
                        packageId: manifest.packageId
                    ), isDirectory: true)
                    do {
                        kitURLs = try OfflineKitGenerator.write(kit, to: dir)
                        await log("[kit] Offline deployment kit written to \(dir.appendingPathComponent("OfflineKit").path)")
                    } catch {
                        await log("[warn] Could not write the offline kit: \(error.localizedDescription)")
                    }
                }
                var result = packaged
                if !kitURLs.isEmpty {
                    result = WinTunerPackageResult(
                        manifestResolved: result.manifestResolved, installerDownloaded: result.installerDownloaded,
                        sha256Verified: result.sha256Verified, scriptsGenerated: result.scriptsGenerated,
                        intuneWinCreated: result.intuneWinCreated, stdout: result.stdout, stderr: result.stderr,
                        exitCode: result.exitCode, outputFileURLs: result.outputFileURLs + kitURLs,
                        startedAt: result.startedAt, finishedAt: result.finishedAt)
                }
                await log("[3/3] Done. \(result.outputFileURLs.count) output file(s).")
                await MainActor.run {
                    self.isRunning = false
                    self.quickStage = nil
                    self.packageResult = result
                    self.phase = .results
                }
            } catch is CancellationError {
                await log("[cancelled] Stopped by user.")
                await MainActor.run { self.isRunning = false; self.quickStage = nil; self.quickError = "Cancelled." }
            } catch {
                await log("[error] \(error.localizedDescription)")
                await MainActor.run { self.isRunning = false; self.quickStage = nil; self.quickError = error.localizedDescription }
            }
        }
    }

    func cancelPackaging() {
        isCancelRequested = true
        packagingTask?.cancel()
    }

    /// Whether the phase indicator may jump to `target`. Navigation is limited
    /// to steps whose prerequisites already exist, is disabled while a
    /// packaging run is active, and never enters `.packaging` — packaging
    /// only starts from the explicit Package button via `beginPackaging`.
    func canNavigate(to target: WinTunerPhase) -> Bool {
        guard !isRunning, !isResolvingManifest, target != phase else { return false }
        switch target {
        case .search: return true
        case .select: return selectedPackage != nil
        case .configure, .review: return resolvedManifest != nil
        case .packaging: return false
        case .results: return packageResult != nil
        }
    }

    /// Jumps to `target` without discarding any state, so the user can move
    /// back and forth through the steps they have already completed.
    func navigate(to target: WinTunerPhase) {
        guard canNavigate(to: target) else { return }
        phase = target
    }

    /// Re-attempts whatever step failed for the current phase, without
    /// discarding unrelated state (e.g. retrying manifest resolution keeps
    /// the selected package and version list intact).
    func retryCurrentPhase() {
        switch phase {
        case .search:
            break
        case .select:
            Task { await loadVersions() }
        case .configure:
            if let selectedVersion {
                Task { await resolveManifest(version: selectedVersion) }
            }
        case .review:
            break
        case .packaging:
            Task { await beginPackaging() }
        case .results:
            break
        }
    }

    /// Resets the whole flow back to Search, e.g. for "Package Another
    /// Application".
    func reset() {
        packagingTask?.cancel()
        phase = .search
        selectedPackage = nil
        availableVersions = []
        selectedVersion = nil
        resolvedManifest = nil
        configuration = .draft(packageId: "")
        packageResult = nil
        liveLogLines = []
        runError = nil
        quickCommand = ""
        quickError = nil
        quickStage = nil
        updatePlan = nil
        updateSpec = nil
        completedUpdate = nil
        isRunning = false
        loadVersionsError = nil
        resolveManifestError = nil
    }
}
