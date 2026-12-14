import XCTest
@testable import AppPackageBuilder

final class MDMLogAnalysisServiceTests: XCTestCase {
    func testDetectsIntuneWin32SourceAndDetectionFailure() throws {
        let document = MDMLogDocument(
            name: "IntuneManagementExtension.log",
            text: "2026-11-18T10:14:03Z [Win32App] Starting install\n2026-11-18T10:14:29Z [Detection] ERROR 0x87D1041C: App installation failed because detection rule was not detected",
            encoding: "UTF-8"
        )

        let analysis = try MDMLogAnalysisService.analyze(documents: [document])

        XCTAssertEqual(analysis.source, "Intune")
        XCTAssertEqual(analysis.platform, "Windows")
        XCTAssertEqual(analysis.issues.count, 1)
        XCTAssertEqual(analysis.issues[0].category, .detection)
        XCTAssertEqual(analysis.issues[0].errorCode, "0x87D1041C")
        XCTAssertEqual(analysis.issues[0].evidenceLines.first?.lineNumber, 2)
        XCTAssertTrue(analysis.issues[0].simplifiedExplanation.contains("detection rule"))
    }

    func testDetectsCompanyPortalBeforeGenericIntune() throws {
        let document = MDMLogDocument(name: "portal.log", text: "Company Portal Microsoft.Intune.CompanyPortal sync failed", encoding: "UTF-8")
        XCTAssertEqual(try MDMLogAnalysisService.analyze(documents: [document]).source, "Company Portal")
    }

    func testIMELogImpliesWindowsWithoutExplicitPlatformName() throws {
        let document = MDMLogDocument(name: "IntuneManagementExtension.log", text: "App installation failed with 0x87D1041C", encoding: "UTF-8")
        XCTAssertEqual(try MDMLogAnalysisService.analyze(documents: [document]).platform, "Windows")
    }

    func testClassifiesCommonDeploymentScenarios() throws {
        let scenarios: [(String, MDMLogCategory)] = [
            ("ERROR update failed because supersedence could not be applied", .update),
            ("ERROR Windows Update installation failed", .osUpdate),
            ("WARNING Company Portal sync failed", .sync),
            ("ERROR MDM command timed out", .command),
            ("App deployment pending", .pending),
            ("ERROR DNS name resolution failed while downloading content", .download),
            ("ERROR profile permission denied by PPPC", .permissions),
            ("ERROR PowerShell script exited with code 1", .script)
        ]

        for (line, expected) in scenarios {
            let result = try MDMLogAnalysisService.analyze(documents: [MDMLogDocument(name: "events.log", text: line, encoding: "UTF-8")])
            XCTAssertEqual(result.issues.first?.category, expected, line)
        }
    }

    func testMapsDocumentedWindowsErrorCodes() throws {
        let cases: [(String, MDMLogCategory, String)] = [
            ("0x80070005", .permissions, "access denied"),
            ("0x80072EE7", .download, "resolve the server name"),
            ("0x80072EFD", .download, "establish a connection"),
            ("0x80070643", .installation, "fatal error")
        ]
        for (code, category, explanation) in cases {
            let result = try MDMLogAnalysisService.analyze(documents: [MDMLogDocument(name: "windows.log", text: "ERROR \(code)", encoding: "UTF-8")])
            XCTAssertEqual(result.issues.first?.category, category)
            XCTAssertTrue(result.issues.first?.simplifiedExplanation.localizedCaseInsensitiveContains(explanation) == true)
        }
    }

    func testBuiltInSamplesAreSanitizedAndAnalyzeWithExpectedSource() throws {
        for sample in MDMLogSample.allCases {
            let result = try MDMLogAnalysisService.analyze(documents: [sample.document], source: sample.source, platform: sample.platform)
            XCTAssertEqual(result.source, sample.source.rawValue)
            XCTAssertEqual(result.platform, sample.platform.rawValue)
            XCTAssertFalse(result.documents[0].text.contains("@"), "Sample should not contain a real email address")
            XCTAssertFalse(result.issues.isEmpty, "\(sample.rawValue) should demonstrate at least one finding")
        }
    }

    func testSeverityFiltersIncludeExpectedLevels() {
        XCTAssertTrue(MDMLogSeverityFilter.all.includes(.informational))
        XCTAssertTrue(MDMLogSeverityFilter.high.includes(.critical))
        XCTAssertTrue(MDMLogSeverityFilter.high.includes(.high))
        XCTAssertFalse(MDMLogSeverityFilter.high.includes(.medium))
        XCTAssertTrue(MDMLogSeverityFilter.critical.includes(.critical))
        XCTAssertFalse(MDMLogSeverityFilter.critical.includes(.high))
    }

    func testRedactsCredentialsAndIdentifiersBeforeCloudUse() {
        let result = MDMLogAnalysisService.redacted("Bearer abcdefghijklmnopqrstuvwxyz api_key=sk-secret user=alex@example.com serial_number=SERIAL123 tenant_id=tenant-1 ip=10.1.2.3")
        for sensitive in ["abcdefghijklmnopqrstuvwxyz", "sk-secret", "alex@example.com", "SERIAL123", "tenant-1", "10.1.2.3"] {
            XCTAssertFalse(result.text.contains(sensitive), "Expected \(sensitive) to be redacted")
        }
        XCTAssertGreaterThanOrEqual(result.total, 5)
    }

    func testDetectsUTF16AndRejectsUnsupportedTypesAndLimits() throws {
        let utf16 = Data([0xFF, 0xFE, 0x45, 0x00, 0x52, 0x00, 0x52, 0x00])
        XCTAssertEqual(try MDMLogAnalysisService.decode(data: utf16, name: "events.log").text, "ERR")
        XCTAssertThrowsError(try MDMLogAnalysisService.validateFile(name: "trace.etl", byteCount: 20))
        XCTAssertThrowsError(try MDMLogAnalysisService.validateFile(name: "large.log", byteCount: MDMLogAnalysisService.maximumFileBytes + 1))
        XCTAssertThrowsError(try MDMLogAnalysisService.analyze(documents: []))
    }

    func testAIResponseMustMatchShapeAndCiteExistingLines() throws {
        let response = #"{"summary":"Install was not detected.","rootCause":"Detection mismatch.","confidence":"Medium","recommendedActions":["Check rule"],"evidenceLineNumbers":[4],"assumptions":[]}"#
        XCTAssertNotNil(MDMLogAnalysisService.validateAIResponse(response, allowedLineNumbers: [4]))
        XCTAssertNil(MDMLogAnalysisService.validateAIResponse(response, allowedLineNumbers: [2]))
        XCTAssertNil(MDMLogAnalysisService.validateAIResponse(#"{"summary":"x"}"#, allowedLineNumbers: []))
    }
}