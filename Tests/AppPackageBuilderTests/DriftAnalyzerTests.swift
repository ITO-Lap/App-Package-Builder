import XCTest
@testable import AppPackageBuilder

final class DriftAnalyzerTests: XCTestCase {

    private func app(
        bundleID: String? = "com.example.app",
        team: String? = "TEAM1234",
        requirement: String? = "identifier \"com.example.app\" and anchor apple generic",
        version: String? = "1.0",
        signed: Bool = true,
        notarized: Bool = true,
        declared: [PPPCService] = []
    ) -> AppSignatureInfo {
        AppSignatureInfo(
            appPath: "/Applications/Example.app",
            appName: "Example",
            bundleIdentifier: bundleID,
            teamIdentifier: team,
            codeRequirement: requirement,
            executablePath: nil,
            isSigned: signed,
            isNotarized: notarized,
            declaredPrivacyServices: declared,
            shortVersion: version
        )
    }

    private func snapshot(
        app: AppSignatureInfo,
        extensions: [DetectedSystemExtension] = [],
        items: [DetectedBackgroundItem] = [],
        pppc: [String: String] = [:],
        approved: [String] = [],
        managedItems: [String] = []
    ) -> ManagedSettingsSnapshot {
        ManagedSettingsSnapshot(
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000),
            app: app,
            systemExtensions: extensions,
            backgroundItems: items,
            configuredPPPC: pppc,
            approvedExtensionIdentifiers: approved,
            managedBackgroundItemIDs: managedItems
        )
    }

    private func ext(_ id: String, team: String? = "TEAM1234") -> DetectedSystemExtension {
        DetectedSystemExtension(identifier: id, pointKind: .networkExtension, networkProviderKind: .contentFilter, teamIdentifier: team, bundlePath: "/tmp/\(id).appex")
    }

    private func item(_ id: String, kind: BackgroundItemKind = .launchAgent) -> DetectedBackgroundItem {
        DetectedBackgroundItem(kind: kind, identifier: id, path: "/tmp/\(id).plist", isRequiredForOperation: false)
    }

    // MARK: - Identity

    func testIdenticalSnapshotsProduceNoFindings() {
        let base = snapshot(app: app())
        XCTAssertTrue(DriftAnalyzer.analyze(baseline: base, current: base).isEmpty)
    }

    func testVersionOnlyChangeIsInfoOnly() {
        let findings = DriftAnalyzer.analyze(baseline: snapshot(app: app(version: "1.0")), current: snapshot(app: app(version: "1.1")))
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings.first?.severity, .info)
    }

    func testCodeRequirementChangeBreaksConfiguredPPPCRules() {
        let base = snapshot(app: app(requirement: "old"), pppc: ["ScreenCapture": "Deny", "Camera": "Deny"])
        let updated = snapshot(app: app(requirement: "new"))
        let finding = DriftAnalyzer.analyze(baseline: base, current: updated).first { $0.title == "Code requirement changed" }
        XCTAssertEqual(finding?.severity, .breaking)
        XCTAssertTrue(finding?.detail.contains("2 PPPC rule") ?? false)
    }

    func testCodeRequirementChangeIsOnlyAWarningWithoutPPPCRules() {
        let finding = DriftAnalyzer.analyze(baseline: snapshot(app: app(requirement: "old")), current: snapshot(app: app(requirement: "new"))).first { $0.title == "Code requirement changed" }
        XCTAssertEqual(finding?.severity, .warning)
    }

    func testTeamIDChangeIsBreaking() {
        let findings = DriftAnalyzer.analyze(baseline: snapshot(app: app(team: "AAA")), current: snapshot(app: app(team: "BBB")))
        XCTAssertEqual(findings.first { $0.title == "Team ID changed" }?.severity, .breaking)
    }

    func testLosingSignatureIsBreaking() {
        let findings = DriftAnalyzer.analyze(baseline: snapshot(app: app()), current: snapshot(app: app(signed: false, notarized: false)))
        XCTAssertEqual(findings.first { $0.title == "App is no longer signed" }?.severity, .breaking)
    }

    // MARK: - Privacy

    func testNewDeclaredPrivacyServiceIsAWarning() {
        let findings = DriftAnalyzer.analyze(baseline: snapshot(app: app(declared: [.microphone])), current: snapshot(app: app(declared: [.microphone, .camera])))
        let finding = findings.first { $0.title == "New privacy request: Camera" }
        XCTAssertEqual(finding?.severity, .warning)
        XCTAssertTrue(finding?.recommendation.contains("cannot silently allow") ?? false)
    }

    func testRemovedPrivacyServiceWithRuleSuggestsCleanup() {
        let base = snapshot(app: app(declared: [.camera]), pppc: ["Camera": "Deny"])
        let finding = DriftAnalyzer.analyze(baseline: base, current: snapshot(app: app(declared: []))).first { $0.title == "Privacy request removed: Camera" }
        XCTAssertEqual(finding?.severity, .info)
        XCTAssertTrue(finding?.recommendation.contains("Remove") ?? false)
    }

    // MARK: - Extensions

    func testNewExtensionIsBreakingWhenProfileManagesExtensions() {
        let base = snapshot(app: app(), extensions: [ext("com.example.filter")], approved: ["com.example.filter"])
        let updated = snapshot(app: app(), extensions: [ext("com.example.filter"), ext("com.example.proxy")])
        let finding = DriftAnalyzer.analyze(baseline: base, current: updated).first { $0.title.contains("com.example.proxy") }
        XCTAssertEqual(finding?.severity, .breaking)
    }

    func testNewExtensionIsAWarningWhenNothingIsManaged() {
        let updated = snapshot(app: app(), extensions: [ext("com.example.proxy")])
        let finding = DriftAnalyzer.analyze(baseline: snapshot(app: app()), current: updated).first { $0.title.contains("com.example.proxy") }
        XCTAssertEqual(finding?.severity, .warning)
    }

    func testExtensionTeamChangeIsBreaking() {
        let base = snapshot(app: app(), extensions: [ext("com.example.filter", team: "AAA")])
        let updated = snapshot(app: app(), extensions: [ext("com.example.filter", team: "BBB")])
        let finding = DriftAnalyzer.analyze(baseline: base, current: updated).first { $0.title.hasPrefix("Extension Team ID changed") }
        XCTAssertEqual(finding?.severity, .breaking)
    }

    func testDuplicateExtensionIdentifiersDoNotCrash() {
        let base = snapshot(app: app(), extensions: [ext("dup"), ext("dup")])
        XCTAssertNoThrow(DriftAnalyzer.analyze(baseline: base, current: base))
    }

    // MARK: - Background items

    func testNewBackgroundItemIsAWarning() {
        let updated = snapshot(app: app(), items: [item("com.example.daemon", kind: .launchDaemon)])
        let findings = DriftAnalyzer.analyze(baseline: snapshot(app: app()), current: updated)
        XCTAssertEqual(findings.first?.severity, .warning)
        XCTAssertTrue(findings.first?.title.contains("com.example.daemon") ?? false)
    }

    func testRemovedManagedBackgroundItemSuggestsRuleCleanup() {
        let launchAgent = item("com.example.agent")
        let base = snapshot(app: app(), items: [launchAgent], managedItems: [launchAgent.id])
        let finding = DriftAnalyzer.analyze(baseline: base, current: snapshot(app: app())).first
        XCTAssertEqual(finding?.severity, .info)
        XCTAssertTrue(finding?.recommendation.contains("Remove its rule") ?? false)
    }

    // MARK: - Ordering and report

    func testFindingsAreSortedMostSevereFirst() {
        let base = snapshot(app: app(team: "AAA", version: "1.0"))
        let updated = snapshot(app: app(team: "BBB", version: "2.0"), items: [item("com.example.agent")])
        let severities = DriftAnalyzer.analyze(baseline: base, current: updated).map(\.severity)
        XCTAssertEqual(severities, severities.sorted(by: >))
        XCTAssertEqual(severities.first, .breaking)
    }

    func testMarkdownReportListsFindingsAndCounts() {
        let base = snapshot(app: app(team: "AAA"))
        let updated = snapshot(app: app(team: "BBB"))
        let findings = DriftAnalyzer.analyze(baseline: base, current: updated)
        let report = DriftReportFormatter.markdown(baseline: base, current: updated, findings: findings)
        XCTAssertTrue(report.contains("Team ID changed"))
        XCTAssertTrue(report.contains("breaking"))
    }

    // MARK: - Baseline store

    func testBaselineStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drift-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DriftBaselineStore(directory: dir)
        let original = snapshot(app: app(declared: [.camera]), extensions: [ext("com.example.filter")], items: [item("com.example.agent")], pppc: ["Camera": "Deny"])

        try store.save(original)
        let loaded = try XCTUnwrap(store.load(bundleIdentifier: "com.example.app"))
        XCTAssertEqual(loaded, original)
    }

    func testBaselineStoreRejectsMissingBundleIdentifier() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drift-\(UUID().uuidString)")
        let store = DriftBaselineStore(directory: dir)
        XCTAssertThrowsError(try store.save(snapshot(app: app(bundleID: nil))))
    }

    func testBaselineStoreSanitisesUnsafeBundleIdentifiers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drift-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DriftBaselineStore(directory: dir)
        try store.save(snapshot(app: app(bundleID: "../../evil")))
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(files.count, 1)
        XCTAssertFalse(files[0].contains("/"))
    }
}
