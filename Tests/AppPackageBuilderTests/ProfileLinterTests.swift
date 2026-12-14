import XCTest
@testable import AppPackageBuilder

final class ProfileLinterTests: XCTestCase {
    let generator = ProfileGeneratorService()

    private func app() -> AppSignatureInfo {
        AppSignatureInfo(
            appPath: "/Applications/Example.app",
            appName: "Example",
            bundleIdentifier: "com.example.app",
            teamIdentifier: "TEAM123456",
            codeRequirement: "identifier \"com.example.app\" and anchor apple generic",
            executablePath: nil,
            isSigned: true,
            isNotarized: false
        )
    }

    private func profile(_ payloads: [[String: Any]]) throws -> [String: Any] {
        try generator.combineIntoMobileconfig(payloads: payloads, organizationIdentifier: "com.test.profile", displayName: "Test")
    }

    private func pppc(_ entries: [PPPCEntry]) throws -> [String: Any] {
        try generator.generatePPPCPayload(app: app(), entries: entries, payloadIdentifierPrefix: "com.test.profile")
    }

    private func ruleIDs(_ issues: [ProfileLintIssue]) -> Set<String> {
        Set(issues.map(\.ruleID))
    }

    // MARK: - Clean profiles

    func testGeneratedProfileHasNoErrors() throws {
        let notifications = try generator.generateNotificationsPayload(app: app(), settings: NotificationSettings(), payloadIdentifierPrefix: "com.test.profile")
        let issues = ProfileLinter.lint(profile: try profile([try pppc([PPPCEntry(service: .accessibility, decision: .deny)]), notifications]))
        XCTAssertFalse(issues.contains { $0.severity == .error }, "\(issues)")
    }

    func testCombinedProfileIsDeviceScoped() throws {
        let combined = try profile([try pppc([PPPCEntry(service: .accessibility, decision: .deny)])])
        XCTAssertEqual(combined["PayloadScope"] as? String, "System")
    }

    func testEmptyProfileIsAnError() {
        let issues = ProfileLinter.lint(profile: ["PayloadContent": [[String: Any]]()])
        XCTAssertTrue(ruleIDs(issues).contains("empty-profile"))
    }

    // MARK: - PPPC rules

    func testHandBuiltCameraAllowIsAnError() throws {
        var payload = try pppc([PPPCEntry(service: .microphone, decision: .deny)])
        let rule: [String: Any] = ["Identifier": "com.example.app", "IdentifierType": "bundleID", "CodeRequirement": "x", "Allowed": true]
        payload["Services"] = ["Camera": [rule]]
        let issues = ProfileLinter.lint(profile: try profile([payload]))
        XCTAssertTrue(ruleIDs(issues).contains("pppc-unsupported-allow"))
    }

    func testFullDiskAccessAllowIsAHighRiskWarning() throws {
        let issues = ProfileLinter.lint(profile: try profile([try pppc([PPPCEntry(service: .fullDiskAccess, decision: .allow)])]))
        let finding = issues.first { $0.ruleID == "pppc-high-risk" }
        XCTAssertEqual(finding?.severity, .warning)
    }

    func testRuleWithNoDecisionIsAnError() throws {
        var payload = try pppc([PPPCEntry(service: .accessibility, decision: .deny)])
        let rule: [String: Any] = ["Identifier": "com.example.app", "CodeRequirement": "x"]
        payload["Services"] = ["Accessibility": [rule]]
        XCTAssertTrue(ruleIDs(ProfileLinter.lint(profile: try profile([payload]))).contains("pppc-no-decision"))
    }

    func testAppleEventsWithoutTargetIsAnError() throws {
        var payload = try pppc([PPPCEntry(service: .accessibility, decision: .deny)])
        let rule: [String: Any] = ["Identifier": "com.example.app", "CodeRequirement": "x", "Allowed": true]
        payload["Services"] = ["AppleEvents": [rule]]
        XCTAssertTrue(ruleIDs(ProfileLinter.lint(profile: try profile([payload]))).contains("pppc-apple-events-target"))
    }

    // MARK: - Structure

    func testDuplicatePayloadIdentifiersAreErrors() throws {
        let one = try pppc([PPPCEntry(service: .accessibility, decision: .deny)])
        let two = try pppc([PPPCEntry(service: .inputMonitoring, decision: .deny)])
        XCTAssertTrue(ruleIDs(ProfileLinter.lint(profile: try profile([one, two]))).contains("duplicate-identifier"))
    }

    func testMissingScopeOnPPPCIsAWarning() throws {
        var combined = try profile([try pppc([PPPCEntry(service: .accessibility, decision: .deny)])])
        combined.removeValue(forKey: "PayloadScope")
        let finding = ProfileLinter.lint(profile: combined).first { $0.ruleID == "payload-scope" }
        XCTAssertEqual(finding?.severity, .warning)
    }

    func testUnknownPayloadTypeIsAWarning() throws {
        let unknown: [String: Any] = [
            "PayloadType": "com.example.invented", "PayloadIdentifier": "com.test.x",
            "PayloadUUID": UUID().uuidString, "PayloadVersion": 1, "PayloadDisplayName": "X"
        ]
        XCTAssertTrue(ruleIDs(ProfileLinter.lint(profile: try profile([unknown]))).contains("unknown-payload-type"))
    }

    func testInvalidUUIDIsAnError() throws {
        var payload = try pppc([PPPCEntry(service: .accessibility, decision: .deny)])
        payload["PayloadUUID"] = "not-a-uuid"
        XCTAssertTrue(ruleIDs(ProfileLinter.lint(profile: try profile([payload]))).contains("invalid-uuid"))
    }

    // MARK: - Login items and extensions

    func testGeneratedLoginItemsPayloadUsesRealTypeAndRuleTypes() throws {
        let payload = try generator.generateManagedLoginItemsPayload(
            rules: [(type: .label, value: "com.example.agent", comment: ""), (type: .bundleIdentifier, value: "com.example.login", comment: "")],
            payloadIdentifierPrefix: "com.test.profile"
        )
        XCTAssertEqual(payload["PayloadType"] as? String, "com.apple.servicemanagement")
        let issues = ProfileLinter.lint(profile: try profile([payload]))
        XCTAssertFalse(issues.contains { $0.severity == .error }, "\(issues)")
    }

    func testInvalidLoginItemRuleTypeIsAnError() throws {
        var payload = try generator.generateManagedLoginItemsPayload(rules: [(type: .label, value: "x", comment: "")], payloadIdentifierPrefix: "com.test.profile")
        let rule: [String: Any] = ["RuleType": "Identifier", "RuleValue": "x"]
        payload["Rules"] = [rule]
        XCTAssertTrue(ruleIDs(ProfileLinter.lint(profile: try profile([payload]))).contains("login-items-rule-type"))
    }

    func testMalformedTeamIDIsAWarning() throws {
        let ext = DetectedSystemExtension(identifier: "com.example.ext", pointKind: .networkExtension, networkProviderKind: .contentFilter, teamIdentifier: "bad", bundlePath: "/tmp/x")
        let payload = try generator.generateSystemExtensionPolicyPayload(extensions: [ext], allowUserOverrides: false, payloadIdentifierPrefix: "com.test.profile")
        XCTAssertTrue(ruleIDs(ProfileLinter.lint(profile: try profile([payload]))).contains("sysext-team-format"))
    }

    // MARK: - Minimum macOS

    func testManagedLoginItemsRequireMacOS13() throws {
        let payload = try generator.generateManagedLoginItemsPayload(rules: [(type: .label, value: "x", comment: "")], payloadIdentifierPrefix: "com.test.profile")
        let minimum = ProfileLinter.minimumMacOS(of: [payload])
        XCTAssertEqual(minimum?.version, "13")
    }

    func testAuthorizationKeyRequiresMacOS11() throws {
        let payload = try pppc([PPPCEntry(service: .screenRecording, decision: .allowStandardUserToApprove)])
        XCTAssertEqual(ProfileLinter.minimumMacOS(of: [payload])?.version, "11")
    }

    // MARK: - Ordering

    func testIssuesAreSortedMostSevereFirst() throws {
        var payload = try pppc([PPPCEntry(service: .fullDiskAccess, decision: .allow)])
        payload["PayloadUUID"] = "not-a-uuid"
        let severities = ProfileLinter.lint(profile: try profile([payload])).map(\.severity)
        XCTAssertEqual(severities, severities.sorted(by: >))
        XCTAssertEqual(severities.first, .error)
    }
}
