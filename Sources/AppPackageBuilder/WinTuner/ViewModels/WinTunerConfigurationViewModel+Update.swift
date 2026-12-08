import Foundation

/// "Update Existing App" mode. Two steps, so nothing is built unreviewed:
/// `prepareUpdate()` resolves and generates a plan shown in the UI;
/// `confirmUpdateBuild()` writes the scripts and wraps the `.intunewin`.
extension WinTunerConfigurationViewModel {

    /// Accepts a full command or a bare package ID in Update mode.
    static func normalizedUpdateCommand(_ input: String) -> String {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, !t.contains(where: \.isWhitespace), WinGetManifestPath.isValidId(t) {
            return "winget upgrade --exact --id \(t)"
        }
        return t
    }

    var updateInputsLocked: Bool { isRunning || updatePlan != nil }

    /// Entry point of the quick card's primary button.
    func beginQuickAction() {
        guard deploymentMode == .updateExisting else { beginQuickPackage(); return }
        if updateScriptMode {
            prepareUpdate()
        } else {
            quickCommand = Self.normalizedUpdateCommand(quickCommand)
            liveLogLines = ["[update] Packaging the installer (not a winget script). The installer must upgrade in place when run silently over an existing install."]
            beginQuickPackage()
        }
    }

    func cancelUpdatePlan() {
        updatePlan = nil
        updateSpec = nil
    }

    func prepareUpdate() {
        guard !isRunning else { return }
        let parsed: ParsedWinGetCommand
        do {
            parsed = try WinGetCommandParser.parse(Self.normalizedUpdateCommand(quickCommand))
        } catch {
            quickError = error.localizedDescription
            return
        }
        quickError = nil
        runError = nil
        completedUpdate = nil
        isCancelRequested = false
        isRunning = true
        quickStage = "Resolving latest version"
        liveLogLines = ["$ winget upgrade --id \(parsed.packageId) --exact   (update package)"]

        let requestedTarget = updateTargetVersion.trimmingCharacters(in: .whitespaces)
        let current = updateCurrentVersion.trimmingCharacters(in: .whitespaces)
        let intuneName = updateExistingIntuneApp.trimmingCharacters(in: .whitespacesAndNewlines)
        let installIfMissing = updateInstallIfMissing
        let timeout = updateTimeoutMinutes

        Task { [weak self, manifestService] in
            guard let self else { return }
            var name = WinGetManifestPath.splitPublisherAndPackage(id: parsed.packageId).packageName
            var target = requestedTarget.isEmpty ? (parsed.version ?? "") : requestedTarget
            var messages: [String] = []
            do {
                let manifest = try await manifestService.fetchInstallerManifest(
                    packageId: parsed.packageId,
                    version: target.isEmpty ? nil : target,
                    architecture: parsed.architecture ?? .x64,
                    installerType: nil
                )
                if let n = manifest.expectedOutputName, !n.isEmpty { name = n }
                if target.isEmpty { target = manifest.version }
                messages.append("[1/2] \(parsed.packageId): latest published version is \(manifest.version).")
            } catch {
                messages.append("[warn] Could not resolve \(parsed.packageId) from the WinGet manifests (\(error.localizedDescription)). Continuing without a known target version.")
            }
            let spec = WinGetUpdateSpec(
                packageId: parsed.packageId, appName: name,
                currentVersion: current.isEmpty ? nil : current,
                targetVersion: target.isEmpty ? nil : target,
                existingIntuneApp: intuneName.isEmpty ? nil : intuneName,
                installIfMissing: installIfMissing, timeoutMinutes: timeout
            )
            await MainActor.run {
                self.liveLogLines.append(contentsOf: messages)
                self.isRunning = false
                self.quickStage = nil
                do {
                    self.updatePlan = try WinGetUpdateGenerator.generate(spec)
                    self.updateSpec = spec
                    self.liveLogLines.append("[review] Review the update plan below, then build.")
                } catch {
                    self.quickError = error.localizedDescription
                }
            }
        }
    }

    func confirmUpdateBuild() {
        guard !isRunning, let plan = updatePlan, let spec = updateSpec else { return }
        guard let wrapper = commandRunner as? WinTunerWrapping else {
            quickError = "This build cannot create .intunewin files."
            return
        }
        quickError = nil
        isRunning = true
        quickStage = "Building .intunewin"
        let outputBase = configuration.outputDirectory
        let started = Date()

        packagingTask = Task { [weak self] in
            guard let self else { return }
            func log(_ line: String) async { await MainActor.run { self.liveLogLines.append(line) } }
            do {
                let appDir = WinTunerOutputNaming.applicationOutputDirectory(
                    baseDirectory: outputBase, applicationName: spec.appName, packageId: spec.packageId)
                let versionPart = WinGetUpdateGenerator.safeName(spec.targetVersion ?? "latest", fallback: "latest")
                let outDir = URL(fileURLWithPath: appDir, isDirectory: true).appendingPathComponent("Update-\(versionPart)", isDirectory: true)
                let sourceDir = outDir.appendingPathComponent("package-source", isDirectory: true)
                try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
                // A re-run replaces the previous build for the same version.
                for old in (try? FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: nil)) ?? []
                where old.pathExtension == "intunewin" { try? FileManager.default.removeItem(at: old) }

                var written: [URL] = []
                for f in plan.packageFiles {
                    let url = sourceDir.appendingPathComponent(f.name)
                    try f.content.write(to: url, atomically: true, encoding: .utf8)
                }
                for f in plan.sideFiles {
                    let url = outDir.appendingPathComponent(f.name)
                    try f.content.write(to: url, atomically: true, encoding: .utf8)
                    written.append(url)
                }
                await log("[2/2] Wrapping \(plan.setupFileName) into an .intunewin → \(outDir.path)")
                try Task.checkCancellation()
                let intunewin = try await wrapper.wrapIntuneWin(
                    sourceDirectory: sourceDir, setupFile: plan.setupFileName, outputDirectory: outDir,
                    log: { line in Task { @MainActor in self.liveLogLines.append(line) } }
                )
                await log("[done] \(intunewin.lastPathComponent)")
                let result = WinTunerPackageResult(
                    manifestResolved: spec.targetVersion != nil, installerDownloaded: false,
                    sha256Verified: false, scriptsGenerated: true, intuneWinCreated: true,
                    stdout: "", stderr: "", exitCode: 0,
                    outputFileURLs: [intunewin] + written + [sourceDir.appendingPathComponent(plan.setupFileName)],
                    startedAt: started, finishedAt: Date()
                )
                await MainActor.run {
                    self.isRunning = false
                    self.quickStage = nil
                    self.completedUpdate = plan
                    self.updatePlan = nil
                    self.updateSpec = nil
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
}
