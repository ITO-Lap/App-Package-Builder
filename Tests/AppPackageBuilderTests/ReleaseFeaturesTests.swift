import XCTest
@testable import AppPackageBuilder

final class EntitlementEvidenceTests: XCTestCase {
    func testReadsTrueEntitlementsAndIgnoresFalseOnes() {
        let output = """
        Executable=/Applications/X.app/Contents/MacOS/X
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>com.apple.security.device.camera</key><true/>
        <key>com.apple.security.device.audio-input</key><false/>
        <key>com.apple.security.personal-information.calendars</key><true/>
        <key>com.apple.security.app-sandbox</key><true/>
        </dict></plist>
        """
        XCTAssertEqual(EntitlementEvidence.services(fromCodesignOutput: output), [.camera, .calendar])
    }

    func testUnreadableOutputGivesNoEvidenceRatherThanAnError() {
        XCTAssertEqual(EntitlementEvidence.services(fromCodesignOutput: ""), [])
        XCTAssertEqual(EntitlementEvidence.services(fromCodesignOutput: "not a plist <?xml broken"), [])
    }
}

private final class ScriptedRunner: ProcessRunning {
    var calls: [[String]] = []
    var signedContent: String?
    var signExitCode: Int32 = 0

    func run(_ executablePath: String, arguments: [String], currentDirectory: URL?, environment: [String: String]?, onOutputLine: (@Sendable (String) -> Void)?) async throws -> ProcessOutput {
        calls.append(arguments)
        if arguments.starts(with: ["cms", "-S"]) {
            if signExitCode == 0, let out = arguments.last { try? Data("signed".utf8).write(to: URL(fileURLWithPath: out)) }
            return ProcessOutput(exitCode: signExitCode, stdout: "", stderr: signExitCode == 0 ? "" : "could not find certificate\nmore")
        }
        if arguments.starts(with: ["cms", "-D"]) {
            return ProcessOutput(exitCode: 0, stdout: signedContent ?? "", stderr: "")
        }
        return ProcessOutput(exitCode: 0, stdout: "", stderr: "")
    }
}

final class ProfileSigningServiceTests: XCTestCase {
    private var directory: URL!
    private var profile: URL!
    private let identity = ProfileSigningIdentity(name: "Zinnia MDM Signing", sha1: String(repeating: "A", count: 40))

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        profile = directory.appendingPathComponent("app.mobileconfig")
        let dict: [String: Any] = ["PayloadType": "Configuration", "PayloadVersion": 1]
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: profile)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testParsesIdentitiesFromFindIdentityOutput() {
        let text = """
          1) 0123456789ABCDEF0123456789ABCDEF01234567 "Developer ID Application: Zinnia (TEAM123456)"
          2) 0123456789ABCDEF0123456789ABCDEF01234567 "Developer ID Application: Zinnia (TEAM123456)"
          3) FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF "Zinnia MDM Signing"
             3 valid identities found
        """
        let found = ProfileSigningService.parseIdentities(text)
        XCTAssertEqual(found.map(\.name), ["Developer ID Application: Zinnia (TEAM123456)", "Zinnia MDM Signing"])
    }

    func testSignsAndVerifiesWithoutTouchingTheOriginal() async throws {
        let original = try Data(contentsOf: profile)
        let runner = ScriptedRunner()
        runner.signedContent = String(data: original, encoding: .utf8)
        let output = try await ProfileSigningService(runner: runner).sign(profile: profile, identity: identity)
        XCTAssertEqual(output.lastPathComponent, "app-signed.mobileconfig")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: profile), original)
    }

    func testRefusesToOverwriteAnExistingSignedFile() async throws {
        try Data("x".utf8).write(to: ProfileSigningService.signedURL(for: profile))
        do {
            _ = try await ProfileSigningService(runner: ScriptedRunner()).sign(profile: profile, identity: identity)
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is ProfileSigningError)
        }
    }

    func testRemovesTheOutputWhenVerificationFails() async throws {
        let runner = ScriptedRunner()
        runner.signedContent = "different content"
        do {
            _ = try await ProfileSigningService(runner: runner).sign(profile: profile, identity: identity)
            XCTFail("expected an error")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: ProfileSigningService.signedURL(for: profile).path))
        }
    }

    func testSurfacesOnlyTheFirstLineOfASigningError() async {
        let runner = ScriptedRunner()
        runner.signExitCode = 1
        do {
            _ = try await ProfileSigningService(runner: runner).sign(profile: profile, identity: identity)
            XCTFail("expected an error")
        } catch let error as ProfileSigningError {
            XCTAssertEqual(error.errorDescription, "Signing failed: could not find certificate")
        } catch {
            XCTFail("wrong error")
        }
    }
}

final class OpenPullRequestScriptTests: XCTestCase {
    func testScriptQuotesTheAppNameAndNeverInterpolatesItBare() {
        let script = MDMExportService().openPullRequestScript(appName: "Evil'; rm -rf ~ #", safeBundle: "com.example.app")
        XCTAssertTrue(script.hasPrefix("#!/bin/bash"))
        XCTAssertTrue(script.contains("set -euo pipefail"))
        XCTAssertTrue(script.contains("TITLE='Managed settings: Evil'\\''; rm -rf ~ #'"))
        XCTAssertTrue(script.contains("gh pr create"))
        XCTAssertTrue(script.contains("JIRA_KEY"))
        XCTAssertTrue(script.contains("BRANCH=\"managed-settings/com.example.app-"))
    }

    func testGitOpsExportWritesAnExecutableScript() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let profile: [String: Any] = [
            "PayloadType": "Configuration", "PayloadVersion": 1, "PayloadIdentifier": "x", "PayloadUUID": UUID().uuidString,
            "PayloadContent": [["PayloadType": "com.apple.notificationsettings", "PayloadVersion": 1, "PayloadIdentifier": "y", "PayloadUUID": UUID().uuidString]]
        ]
        let urls = try MDMExportService().export(profile: profile, appName: "App", bundleIdentifier: "com.example.app", appVersion: "1", target: .gitOps, lintIssues: [], to: directory)
        let script = try XCTUnwrap(urls.first { $0.lastPathComponent == "open-pr.sh" })
        let permissions = try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions.map { $0 & 0o111 != 0 }, true)
    }
}

final class DriftPromptTests: XCTestCase {
    func testDriftPromptCarriesFindingsAndRedactsPersonalData() {
        let app = AppSignatureInfo(appPath: "/Applications/X.app", appName: "X", bundleIdentifier: "com.x", teamIdentifier: "TEAM123456", codeRequirement: nil, executablePath: nil, isSigned: true, isNotarized: true)
        let finding = DriftFinding(severity: .warning, title: "Team ID changed", detail: "Contact bob@corp.com", recommendation: "Re-extract")
        let prompt = AIAssistantService.driftPrompt(app: app, baselineVersion: "1.0", currentVersion: "2.0", findings: [finding])
        XCTAssertTrue(prompt.user.text.contains("Team ID changed"))
        XCTAssertTrue(prompt.user.text.contains("1.0 -> 2.0"))
        XCTAssertFalse(prompt.user.text.contains("bob@corp.com"))
    }
}
