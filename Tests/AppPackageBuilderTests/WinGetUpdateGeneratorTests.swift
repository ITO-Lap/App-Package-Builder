import XCTest
@testable import AppPackageBuilder

final class WinGetUpdateGeneratorTests: XCTestCase {
    private func spec(missing: Bool = true, target: String? = "18.12.1") -> WinGetUpdateSpec {
        WinGetUpdateSpec(packageId: "Microsoft.VisualStudio.Professional", appName: "Visual Studio Professional",
                         currentVersion: "17.0", targetVersion: target, existingIntuneApp: "VS Pro", installIfMissing: missing)
    }

    func testNamingCommandsAndLogPath() throws {
        let a = try WinGetUpdateGenerator.generate(spec())
        XCTAssertEqual(a.intuneWinBaseName, "Visual-Studio-Professional-Update-18.12.1")
        XCTAssertEqual(a.setupFileName, "Visual-Studio-Professional-Update-18.12.1.ps1")
        XCTAssertTrue(a.installCommand.contains("-File \".\\Visual-Studio-Professional-Update-18.12.1.ps1\""))
        XCTAssertEqual(a.logPath, "C:\\ProgramData\\AppPackageBuilder\\Logs\\Visual-Studio-Professional-Update.log")
        XCTAssertTrue(a.wingetCommand.contains("winget upgrade --id Microsoft.VisualStudio.Professional --exact --silent --accept-package-agreements --accept-source-agreements"))
        XCTAssertTrue(a.wingetCommand.contains("winget install --id"))
    }

    func testUpdateOnlyVersusInstallOrUpdate() throws {
        let only = try WinGetUpdateGenerator.generate(spec(missing: false))
        XCTAssertFalse(only.wingetCommand.contains("winget install"))
        XCTAssertTrue(only.packageFiles[0].content.contains("$InstallIfMissing = $false"))
        XCTAssertTrue(only.warnings.contains { $0.contains("Update only") })
        let both = try WinGetUpdateGenerator.generate(spec(missing: true))
        XCTAssertTrue(both.packageFiles[0].content.contains("$InstallIfMissing = $true"))
    }

    func testDetectionRecommendation() throws {
        let known = try WinGetUpdateGenerator.generate(spec())
        XCTAssertTrue(known.detectionRecommendation.contains(">= 18.12.1"))
        XCTAssertFalse(known.detectionRecommendation.lowercased().hasPrefix("version equals"))
        let unknown = try WinGetUpdateGenerator.generate(spec(target: nil))
        XCTAssertTrue(unknown.warnings.contains { $0.contains("Target version unknown") })
        XCTAssertTrue(unknown.setupFileName.contains("-Update-latest"))
    }

    func testScriptSafeguards() throws {
        let s = try WinGetUpdateGenerator.generate(spec()).packageFiles[0].content
        for needle in ["Resolve-WinGet", "WindowsApps", "ProgramW6432", "sysnative", "--disable-interactivity",
                       "ProgramData", "exit 1", "1460", "3010", "WaitForExit", "taskkill"] {
            XCTAssertTrue(s.contains(needle), "missing \(needle)")
        }
    }

    func testValidationAndInjectionResistance() {
        var bad = spec(); bad.packageId = "x; rm -rf /"
        XCTAssertThrowsError(try WinGetUpdateGenerator.generate(bad))
        bad = spec(); bad.targetVersion = "1.0'; Remove-Item *"
        XCTAssertThrowsError(try WinGetUpdateGenerator.generate(bad))
        bad = spec(); bad.timeoutMinutes = 0
        XCTAssertThrowsError(try WinGetUpdateGenerator.generate(bad))
        var quote = spec(); quote.appName = "Bob's \"App\"; $(evil)"
        let a = try? WinGetUpdateGenerator.generate(quote)
        XCTAssertNotNil(a)
        XCTAssertFalse(a!.packageFiles[0].content.contains("$(evil"))
        XCTAssertTrue(a!.sideFiles.first { $0.name == a!.detectFileName }!.content.contains("Bob''s"))
    }

    func testMetadataIsValidJSONAndNeverClaimsWindowsTested() throws {
        let a = try WinGetUpdateGenerator.generate(spec())
        let meta = a.sideFiles.first { $0.name.hasSuffix(".metadata.json") }!
        let obj = try JSONSerialization.jsonObject(with: Data(meta.content.utf8)) as? [String: Any]
        XCTAssertEqual(obj?["deploymentMode"] as? String, "updateExisting")
        XCTAssertEqual(obj?["windowsInstallationTested"] as? Bool, false)
        XCTAssertEqual(obj?["existingIntuneApp"] as? String, "VS Pro")
    }

    /// Dump scripts for out-of-band PowerShell parsing: BPB_DUMP_DIR=/path swift test --filter testDump
    func testDumpForParsing() throws {
        guard let dir = ProcessInfo.processInfo.environment["BPB_DUMP_DIR"] else { return }
        let a = try WinGetUpdateGenerator.generate(spec())
        for f in a.packageFiles + a.sideFiles {
            try f.content.write(toFile: dir + "/" + f.name, atomically: true, encoding: .utf8)
        }
    }
}

private final class FakeRunner: WinTunerCommandRunning, WinTunerWrapping, @unchecked Sendable {
    var wrapped: (source: URL, setup: String, out: URL)?
    func checkDependencies() async throws -> DependencyStatus { throw CancellationError() }
    func installDependencies(log: @escaping @Sendable (String) -> Void) async throws {}
    func updateWinTuner(log: @escaping @Sendable (String) -> Void) async throws {}
    func runTestPackage(outputDirectory: String, log: @escaping @Sendable (String) -> Void, isCancelled: @escaping () -> Bool) async throws -> WinTunerPackageResult { throw CancellationError() }
    func package(configuration: WinTunerPackageConfiguration, manifest: WinGetInstallerManifest, log: @escaping @Sendable (String) -> Void, isCancelled: @escaping () -> Bool) async throws -> WinTunerPackageResult { throw CancellationError() }
    func wrapIntuneWin(sourceDirectory: URL, setupFile: String, outputDirectory: URL, log: @escaping @Sendable (String) -> Void) async throws -> URL {
        wrapped = (sourceDirectory, setupFile, outputDirectory)
        let url = outputDirectory.appendingPathComponent((setupFile as NSString).deletingPathExtension + ".intunewin")
        try Data("x".utf8).write(to: url)
        return url
    }
}

@MainActor
final class WinTunerUpdateModeTests: XCTestCase {
    func testDefaultsToNewInstallAndBareIdNormalizes() {
        let vm = WinTunerConfigurationViewModel(commandRunner: FakeRunner())
        XCTAssertEqual(vm.deploymentMode, .newInstall)
        XCTAssertEqual(WinTunerConfigurationViewModel.normalizedUpdateCommand("Microsoft.VisualStudio.Professional"),
                       "winget upgrade --exact --id Microsoft.VisualStudio.Professional")
        XCTAssertEqual(WinTunerConfigurationViewModel.normalizedUpdateCommand("winget upgrade --id A.B"), "winget upgrade --id A.B")
    }

    func testParserAcceptsUpgrade() throws {
        XCTAssertEqual(try WinGetCommandParser.parse("winget upgrade --id Microsoft.VisualStudio.Professional --exact --silent").packageId,
                       "Microsoft.VisualStudio.Professional")
        XCTAssertThrowsError(try WinGetCommandParser.parse("winget uninstall --id A.B"))
    }

    func testBuildWritesFilesAndOnlyAfterConfirm() async throws {
        let runner = FakeRunner()
        let vm = WinTunerConfigurationViewModel(commandRunner: runner)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        vm.configuration.outputDirectory = out.path
        let spec = WinGetUpdateSpec(packageId: "7zip.7zip", appName: "7-Zip", currentVersion: nil, targetVersion: "26.06",
                                    existingIntuneApp: nil, installIfMissing: true)
        vm.updateSpec = spec
        vm.updatePlan = try WinGetUpdateGenerator.generate(spec)
        XCTAssertNil(runner.wrapped, "nothing is built before confirmation")
        vm.confirmUpdateBuild()
        for _ in 0..<100 where vm.packageResult == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let result = try XCTUnwrap(vm.packageResult)
        XCTAssertTrue(result.intuneWinCreated)
        XCTAssertEqual(runner.wrapped?.setup, "7-Zip-Update-26.06.ps1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: runner.wrapped!.source.appendingPathComponent("7-Zip-Update-26.06.ps1").path))
        XCTAssertTrue(result.outputFileURLs.contains { $0.lastPathComponent == "7-Zip-Update-26.06.metadata.json" })
        XCTAssertNotNil(vm.completedUpdate)
        XCTAssertNil(vm.updatePlan)
        XCTAssertEqual(vm.phase, .results)
        // detection + readme live next to the .intunewin, not inside it
        XCTAssertFalse(FileManager.default.fileExists(atPath: runner.wrapped!.source.appendingPathComponent("Detect-7-Zip-Update.ps1").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: runner.wrapped!.out.appendingPathComponent("Detect-7-Zip-Update.ps1").path))
    }
}
