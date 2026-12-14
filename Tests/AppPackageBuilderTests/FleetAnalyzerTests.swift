import XCTest
@testable import AppPackageBuilder

final class FleetAnalyzerTests: XCTestCase {

    private func signature(
        name: String,
        bundleID: String?,
        team: String? = "TEAM123456",
        signed: Bool = true,
        services: [PPPCService] = [],
        path: String? = nil
    ) -> AppSignatureInfo {
        var info = AppSignatureInfo(
            appPath: path ?? "/Applications/\(name).app",
            appName: name,
            bundleIdentifier: bundleID,
            teamIdentifier: team,
            codeRequirement: signed ? "identifier \"\(bundleID ?? name)\"" : nil,
            executablePath: nil,
            isSigned: signed,
            isNotarized: signed
        )
        info.declaredPrivacyServices = services
        return info
    }

    private func entry(
        _ signature: AppSignatureInfo,
        extensions: [DetectedSystemExtension] = [],
        items: [DetectedBackgroundItem] = []
    ) -> FleetAppEntry {
        FleetAppEntry(signature: signature, extensions: extensions, backgroundItems: items)
    }

    func testUnsignedAppIsFlaggedAndScoredAsCritical() {
        let unsigned = entry(signature(name: "Rogue", bundleID: "com.example.rogue", team: nil, signed: false))
        let findings = FleetAnalyzer.findings(for: [unsigned])
        XCTAssertTrue(findings.contains { $0.title.contains("Unsigned") && $0.apps == ["Rogue"] })
        XCTAssertGreaterThanOrEqual(unsigned.exposureScore, RiskLevel.critical.weight)
    }

    func testDuplicateBundleIDIsReported() {
        let entries = [
            entry(signature(name: "Zoom", bundleID: "us.zoom.xos")),
            entry(signature(name: "Zoom Copy", bundleID: "us.zoom.xos", path: "/Users/test/Zoom Copy.app"))
        ]
        let findings = FleetAnalyzer.findings(for: entries)
        XCTAssertTrue(findings.contains { $0.title == "Duplicate bundle ID: us.zoom.xos" && $0.apps.count == 2 })
    }

    func testServiceMatrixListsOnlyDeclaredServicesMostSensitiveFirst() {
        let entries = [
            entry(signature(name: "A", bundleID: "a", services: [.camera, .screenRecording])),
            entry(signature(name: "B", bundleID: "b", services: [.camera]))
        ]
        let matrix = FleetAnalyzer.serviceMatrix(for: entries)
        XCTAssertEqual(Set(matrix.map(\.service)), [.camera, .screenRecording])
        XCTAssertEqual(matrix.first { $0.service == .camera }?.apps, ["A", "B"])
        let risks = matrix.map { $0.service.riskLevel }
        XCTAssertEqual(risks, risks.sorted(by: >))
    }

    func testCSVEscapesQuotesCommasAndNeutralisesFormulas() {
        XCTAssertEqual(FleetAnalyzer.csvField("plain"), "plain")
        XCTAssertEqual(FleetAnalyzer.csvField("a,b"), "\"a,b\"")
        XCTAssertEqual(FleetAnalyzer.csvField("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(FleetAnalyzer.csvField("=SUM(A1)"), "'=SUM(A1)")
        XCTAssertEqual(FleetAnalyzer.csvField("@cmd"), "'@cmd")
    }

    func testCSVHasHeaderAndOneRowPerApp() {
        let entries = [entry(signature(name: "A", bundleID: "a")), entry(signature(name: "B", bundleID: "b"))]
        let lines = FleetAnalyzer.csv(entries).split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasPrefix("App,Bundle ID"))
    }

    func testRecommendedPPPCDeniesUndeclaredPersonalDataOnly() {
        let app = entry(signature(name: "Notes", bundleID: "com.example.notes", services: [.microphone]))
        let decisions = Dictionary(uniqueKeysWithValues: FleetAnalyzer.recommendedPPPC(for: app).map { ($0.service, $0.decision) })
        XCTAssertNil(decisions[.microphone], "declared services are left for macOS to prompt")
        XCTAssertEqual(decisions[.camera], .deny)
        XCTAssertNil(decisions[.fullDiskAccess])
        XCTAssertTrue(FleetAnalyzer.recommendationSummary(for: app).contains("Camera=Deny"))
    }

    func testCSVIncludesTheRecommendationColumn() {
        let csv = FleetAnalyzer.csv([entry(signature(name: "A", bundleID: "a"))])
        XCTAssertTrue(csv.contains("Recommended PPPC"))
        XCTAssertTrue(csv.contains("Camera=Deny"))
    }

    func testMarkdownStatesItReflectsDeclarationsNotGrants() {
        let result = FleetScanResult(directory: "/Applications", scannedAt: Date(), entries: [], failures: [FleetScanFailure(path: "/x.app", message: "bad")])
        let text = FleetAnalyzer.markdown(result, findings: [])
        XCTAssertTrue(text.contains("not what has been granted"))
        XCTAssertTrue(text.contains("/x.app: bad"))
    }
}
