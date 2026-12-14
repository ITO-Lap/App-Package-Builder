import XCTest
@testable import AppPackageBuilder

final class ComplianceMapperTests: XCTestCase {

    private func app(declared: [PPPCService] = []) -> AppSignatureInfo {
        AppSignatureInfo(
            appPath: "/Applications/Example.app", appName: "Example", bundleIdentifier: "com.example.app",
            teamIdentifier: "TEAM123456", codeRequirement: "identifier \"com.example.app\"",
            executablePath: nil, isSigned: true, isNotarized: true, declaredPrivacyServices: declared
        )
    }

    private func report(
        app: AppSignatureInfo? = nil,
        entries: [PPPCEntry] = [],
        extensions: [DetectedSystemExtension] = [],
        approved: Set<String> = [],
        items: [DetectedBackgroundItem] = [],
        managed: Set<String> = [],
        justifications: [String: String] = [:]
    ) -> ComplianceReport {
        ComplianceMapper.report(
            app: app ?? self.app(), pppcEntries: entries, extensions: extensions, approvedExtensionIDs: approved,
            backgroundItems: items, managedItemIDs: managed, justifications: justifications,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    // MARK: - Scoring

    func testDenyAddsNoRiskPoints() {
        let result = report(entries: [PPPCEntry(service: .fullDiskAccess, decision: .deny)])
        XCTAssertEqual(result.score, 0)
        XCTAssertEqual(result.rating, .low)
        XCTAssertEqual(result.items.first?.silentGrant, false)
    }

    func testSilentCriticalAllowScoresFullWeight() {
        let result = report(entries: [PPPCEntry(service: .fullDiskAccess, decision: .allow)])
        XCTAssertEqual(result.score, RiskLevel.critical.weight)
        XCTAssertEqual(result.items.first?.silentGrant, true)
    }

    func testStandardUserApprovalScoresHalfWeightButIsNotSilent() {
        let result = report(entries: [PPPCEntry(service: .screenRecording, decision: .allowStandardUserToApprove)])
        XCTAssertEqual(result.score, RiskLevel.critical.weight / 2)
        XCTAssertEqual(result.items.first?.silentGrant, false)
    }

    func testUnconfiguredServicesAreNotReported() {
        XCTAssertTrue(report(entries: [PPPCEntry(service: .accessibility, decision: nil)]).items.isEmpty)
    }

    func testRatingThresholds() {
        let big = report(entries: [PPPCEntry(service: .fullDiskAccess, decision: .allow), PPPCEntry(service: .accessibility, decision: .allow)])
        XCTAssertEqual(big.score, 20)
        XCTAssertEqual(big.rating, .high)
    }

    // MARK: - Justifications

    func testSilentHighRiskGrantWithoutJustificationIsFlagged() {
        let result = report(entries: [PPPCEntry(service: .accessibility, decision: .allow)])
        XCTAssertEqual(result.unjustifiedCount, 1)
    }

    func testJustificationClearsTheFlag() {
        let result = report(entries: [PPPCEntry(service: .accessibility, decision: .allow)], justifications: ["pppc:Accessibility": "Needed for remote control during support sessions."])
        XCTAssertEqual(result.unjustifiedCount, 0)
        XCTAssertEqual(result.items.first?.justification, "Needed for remote control during support sessions.")
    }

    func testWhitespaceOnlyJustificationStillCountsAsMissing() {
        let result = report(entries: [PPPCEntry(service: .accessibility, decision: .allow)], justifications: ["pppc:Accessibility": "   \n"])
        XCTAssertEqual(result.unjustifiedCount, 1)
    }

    func testDenyNeverNeedsJustification() {
        XCTAssertEqual(report(entries: [PPPCEntry(service: .fullDiskAccess, decision: .deny)]).unjustifiedCount, 0)
    }

    // MARK: - Evidence

    func testEvidenceReflectsInfoPlistDeclaration() {
        let declared = report(app: app(declared: [.contacts]), entries: [PPPCEntry(service: .contacts, decision: .allow)])
        XCTAssertTrue(declared.items.first?.evidence.first?.contains("declares") ?? false)

        let undeclared = report(entries: [PPPCEntry(service: .contacts, decision: .allow)])
        XCTAssertTrue(undeclared.items.first?.evidence.first?.contains("does not declare") ?? false)
    }

    func testServiceWithNoUsageKeyAdmitsItCannotVerify() {
        let result = report(entries: [PPPCEntry(service: .accessibility, decision: .allow)])
        XCTAssertTrue(result.items.first?.evidence.first?.contains("cannot be verified") ?? false)
    }

    // MARK: - Extensions and background items

    func testOnlyApprovedExtensionsAreReported() {
        let approvedExt = DetectedSystemExtension(identifier: "com.example.filter", pointKind: .networkExtension, networkProviderKind: .contentFilter, teamIdentifier: "TEAM123456", bundlePath: "/tmp/a")
        let otherExt = DetectedSystemExtension(identifier: "com.example.other", pointKind: .endpointSecurity, networkProviderKind: nil, teamIdentifier: "TEAM123456", bundlePath: "/tmp/b")
        let result = report(extensions: [approvedExt, otherExt], approved: ["com.example.filter"])
        XCTAssertEqual(result.items.map(\.subject), ["com.example.filter"])
        XCTAssertEqual(result.items.first?.risk, .high)
        XCTAssertTrue(result.items.first?.controls.contains(ControlCatalog.nistBoundaryProtection) ?? false)
    }

    func testRootBackgroundItemsAreHighRisk() {
        let daemon = DetectedBackgroundItem(kind: .launchDaemon, identifier: "com.example.daemon", path: "/tmp/d.plist", isRequiredForOperation: false)
        let agent = DetectedBackgroundItem(kind: .launchAgent, identifier: "com.example.agent", path: "/tmp/a.plist", isRequiredForOperation: false)
        let result = report(items: [daemon, agent], managed: [daemon.id, agent.id])
        XCTAssertEqual(result.items.first { $0.subject == "com.example.daemon" }?.risk, .high)
        XCTAssertEqual(result.items.first { $0.subject == "com.example.agent" }?.risk, .medium)
    }

    // MARK: - Ordering and formatting

    func testItemsAreSortedMostRiskyFirst() {
        let result = report(entries: [PPPCEntry(service: .desktopFolder, decision: .allow), PPPCEntry(service: .fullDiskAccess, decision: .allow), PPPCEntry(service: .contacts, decision: .allow)])
        XCTAssertEqual(result.items.map(\.risk), [.critical, .high, .medium])
    }

    func testMarkdownMarksMissingJustificationAndIncludesDisclaimer() {
        let result = report(entries: [PPPCEntry(service: .accessibility, decision: .allow)])
        let text = ComplianceReportFormatter.markdown(result)
        XCTAssertTrue(text.contains("**NOT PROVIDED**"))
        XCTAssertTrue(text.contains("Reviewed by:"))
        XCTAssertTrue(text.contains("not legal or compliance advice"))
        XCTAssertTrue(text.contains("NIST SP 800-53 Rev. 5 AC-6"))
    }

    func testEveryServiceHasARiskLevelAndRationale() {
        for service in PPPCService.allCases {
            XCTAssertFalse(service.riskRationale.isEmpty)
            _ = service.riskLevel
        }
    }
}
