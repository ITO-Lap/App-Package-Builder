import XCTest
@testable import AppPackageBuilder

final class MDMExportServiceTests: XCTestCase {
    private var directory: URL!
    private let service = MDMExportService()

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("mdm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func profile() throws -> [String: Any] {
        let generator = ProfileGeneratorService()
        let app = AppSignatureInfo(
            appPath: "/Applications/Example.app", appName: "Example", bundleIdentifier: "com.example.app",
            teamIdentifier: "TEAM123456", codeRequirement: "identifier \"com.example.app\"",
            executablePath: nil, isSigned: true, isNotarized: false
        )
        let pppc = try generator.generatePPPCPayload(app: app, entries: [PPPCEntry(service: .accessibility, decision: .deny)], payloadIdentifierPrefix: "com.test")
        return try generator.combineIntoMobileconfig(payloads: [pppc], organizationIdentifier: "com.test", displayName: "Managed Settings: Example")
    }

    private func export(_ target: MDMExportTarget, issues: [ProfileLintIssue] = []) throws -> [URL] {
        try service.export(profile: try profile(), appName: "Example", bundleIdentifier: "com.example.app", appVersion: "1.2", target: target, lintIssues: issues, to: directory)
    }

    private func names(_ urls: [URL]) -> Set<String> {
        Set(urls.map(\.lastPathComponent))
    }

    func testJamfExportWritesProfileApiXmlAndReadme() throws {
        let files = names(try export(.jamfPro))
        XCTAssertEqual(files, ["com.example.app-ManagedSettings.mobileconfig", "com.example.app-jamf-classic-api.xml", "README.md"])
    }

    func testJamfXmlEscapesThePlistAndLeavesScopeEmpty() throws {
        let urls = try export(.jamfPro)
        let xmlURL = try XCTUnwrap(urls.first { $0.lastPathComponent.hasSuffix("jamf-classic-api.xml") })
        let xml = try String(contentsOf: xmlURL, encoding: .utf8)
        XCTAssertTrue(xml.contains("<os_x_configuration_profile>"))
        XCTAssertTrue(xml.contains("&lt;?xml"), "the embedded plist must be XML-escaped")
        XCTAssertTrue(xml.contains("<all_computers>false</all_computers>"))
        XCTAssertNotNil(try? XMLDocument(contentsOf: xmlURL, options: []), "the API body must itself be well-formed XML")
    }

    func testKandjiAndIntuneWriteProfileAndReadme() throws {
        XCTAssertEqual(names(try export(.kandji)), ["com.example.app-ManagedSettings.mobileconfig", "README.md"])
        XCTAssertEqual(names(try export(.intune)), ["com.example.app-ManagedSettings.mobileconfig", "README.md"])
    }

    func testWorkspaceOneExportWritesProfileCustomSettingsAndReadme() throws {
        let files = names(try export(.workspaceOne))
        XCTAssertEqual(files, ["com.example.app-ManagedSettings.mobileconfig", "com.example.app-workspaceone-custom-settings.xml", "README.md"])
    }

    func testWorkspaceOneCustomSettingsHoldsBarePayloadDictionaries() throws {
        let urls = try export(.workspaceOne)
        let xmlURL = try XCTUnwrap(urls.first { $0.lastPathComponent.hasSuffix("custom-settings.xml") })
        let xml = try String(contentsOf: xmlURL, encoding: .utf8)
        XCTAssertTrue(xml.hasPrefix("<dict>"))
        XCTAssertTrue(xml.hasSuffix("</dict>"))
        XCTAssertFalse(xml.contains("<plist"), "no plist wrapper")
        XCTAssertFalse(xml.contains("<?xml"), "no XML declaration")
        XCTAssertTrue(xml.contains("com.apple.TCC.configuration-profile-policy"))
        XCTAssertFalse(xml.contains("<string>Configuration</string>"), "the outer profile must not be included")
    }

    func testWorkspaceOneReadmeMentionsDeviceProfile() throws {
        let urls = try export(.workspaceOne)
        let readme = try String(contentsOf: try XCTUnwrap(urls.first { $0.lastPathComponent == "README.md" }), encoding: .utf8)
        XCTAssertTrue(readme.contains("Device Profile"))
        XCTAssertTrue(readme.contains("not been verified"))
    }

    func testIntuneReadmeTellsAdminToUseDeviceChannel() throws {
        let urls = try export(.intune)
        let readme = try String(contentsOf: try XCTUnwrap(urls.first { $0.lastPathComponent == "README.md" }), encoding: .utf8)
        XCTAssertTrue(readme.contains("Device channel"))
        XCTAssertTrue(readme.contains("not been verified"))
    }

    func testGitOpsBundleHasManifestSummaryAndPerPayloadFiles() throws {
        let urls = try export(.gitOps, issues: [ProfileLintIssue(severity: .warning, ruleID: "r", message: "Watch out", fix: "Do x")])
        let files = names(urls)
        XCTAssertTrue(files.contains("profile.mobileconfig"))
        XCTAssertTrue(files.contains("manifest.json"))
        XCTAssertTrue(files.contains("CHANGE-SUMMARY.md"))
        XCTAssertTrue(files.contains { $0.hasPrefix("01-") && $0.hasSuffix(".plist") })

        let manifestURL = try XCTUnwrap(urls.first { $0.lastPathComponent == "manifest.json" })
        let manifest = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        XCTAssertEqual(manifest["bundleIdentifier"] as? String, "com.example.app")
        XCTAssertEqual((manifest["profileSHA256"] as? String)?.count, 64)
        XCTAssertEqual((manifest["lint"] as? [String: Int])?["warnings"], 1)

        let summaryURL = try XCTUnwrap(urls.first { $0.lastPathComponent == "CHANGE-SUMMARY.md" })
        XCTAssertTrue(try String(contentsOf: summaryURL, encoding: .utf8).contains("Watch out"))
    }

    func testExportRefusesToOverwriteExistingFolder() throws {
        _ = try export(.kandji)
        XCTAssertThrowsError(try export(.kandji)) { error in
            guard case MDMExportError.folderExists = error else {
                return XCTFail("expected folderExists, got \(error)")
            }
        }
    }

    func testWrittenProfileIsAValidPlist() throws {
        let urls = try export(.kandji)
        let profileURL = try XCTUnwrap(urls.first { $0.pathExtension == "mobileconfig" })
        let parsed = try PropertyListSerialization.propertyList(from: Data(contentsOf: profileURL), options: [], format: nil) as? [String: Any]
        XCTAssertEqual(parsed?["PayloadType"] as? String, "Configuration")
    }

    func testXMLEscapeHandlesAllSpecialCharacters() {
        XCTAssertEqual(MDMExportService.xmlEscape("<a href=\"x\">&'</a>"), "&lt;a href=&quot;x&quot;&gt;&amp;&apos;&lt;/a&gt;")
    }
}
