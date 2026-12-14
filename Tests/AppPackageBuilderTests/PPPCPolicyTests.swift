import XCTest
@testable import AppPackageBuilder

final class PPPCPolicyTests: XCTestCase {
    let generator = ProfileGeneratorService()

    private func app() -> AppSignatureInfo {
        AppSignatureInfo(
            appPath: "/Applications/Example.app",
            appName: "Example",
            bundleIdentifier: "com.example.app",
            teamIdentifier: "TEAM1234",
            codeRequirement: "identifier \"com.example.app\" and anchor apple generic",
            executablePath: "/Applications/Example.app/Contents/MacOS/Example",
            isSigned: true,
            isNotarized: false
        )
    }

    // MARK: - Capability model

    func testCameraAndMicrophoneAreDenyOnly() {
        XCTAssertEqual(PPPCService.camera.capability.supportedDecisions, [.deny])
        XCTAssertEqual(PPPCService.microphone.capability.supportedDecisions, [.deny])
    }

    func testScreenRecordingAndInputMonitoringOfferStandardUserApproval() {
        for service in [PPPCService.screenRecording, .inputMonitoring] {
            XCTAssertEqual(service.capability.supportedDecisions, [.deny, .allowStandardUserToApprove])
        }
    }

    func testCameraAllowIsRejectedInsteadOfEmittingAnIgnoredRule() {
        XCTAssertThrowsError(try generator.generatePPPCPayload(app: app(), entries: [PPPCEntry(service: .camera, decision: .allow)], payloadIdentifierPrefix: "x")) { error in
            guard case ProfileGeneratorError.unsupportedDecision = error else {
                return XCTFail("expected unsupportedDecision, got \(error)")
            }
        }
    }

    func testCameraDenyIsAccepted() throws {
        let payload = try generator.generatePPPCPayload(app: app(), entries: [PPPCEntry(service: .camera, decision: .deny)], payloadIdentifierPrefix: "x")
        let services = try XCTUnwrap(payload["Services"] as? [String: [[String: Any]]])
        XCTAssertEqual(services["Camera"]?.first?["Allowed"] as? Bool, false)
    }

    func testStandardUserApprovalEmitsAuthorizationKey() throws {
        let payload = try generator.generatePPPCPayload(app: app(), entries: [PPPCEntry(service: .screenRecording, decision: .allowStandardUserToApprove)], payloadIdentifierPrefix: "x")
        let services = try XCTUnwrap(payload["Services"] as? [String: [[String: Any]]])
        let rule = try XCTUnwrap(services["ScreenCapture"]?.first)
        XCTAssertEqual(rule["Authorization"] as? String, "AllowStandardUserToApprove")
        XCTAssertNil(rule["Allowed"])
    }

    func testScreenRecordingSilentAllowIsRejected() {
        XCTAssertThrowsError(try generator.generatePPPCPayload(app: app(), entries: [PPPCEntry(service: .screenRecording, decision: .allow)], payloadIdentifierPrefix: "x"))
    }

    // MARK: - Presets

    func testRecommendedDeniesUndeclaredPersonalDataOnly() {
        let entries = PPPCPresetService.entries(for: .recommended, declaredServices: [.camera, .microphone])
        func decision(_ s: PPPCService) -> PPPCDecision? { entries.first { $0.service == s }?.decision }
        XCTAssertNil(decision(.camera), "declared services stay unconfigured")
        XCTAssertNil(decision(.microphone))
        XCTAssertEqual(decision(.contacts), .deny)
        XCTAssertEqual(decision(.photos), .deny)
        XCTAssertNil(decision(.fullDiskAccess))
        XCTAssertNil(decision(.accessibility))
    }

    func testMinimalPromptsNeverGrantsHighRiskServices() {
        let entries = PPPCPresetService.entries(for: .minimalPrompts, declaredServices: [.calendar])
        func decision(_ s: PPPCService) -> PPPCDecision? { entries.first { $0.service == s }?.decision }
        XCTAssertEqual(decision(.calendar), .allow)
        XCTAssertNil(decision(.fullDiskAccess))
        XCTAssertNil(decision(.accessibility))
        XCTAssertNil(decision(.administratorFiles))
        XCTAssertNil(decision(.appleEvents), "Apple Events needs a target, so it is never preset")
        XCTAssertEqual(decision(.screenRecording), .allowStandardUserToApprove)
    }

    func testEveryPresetProducesAnExportablePPPCPayload() throws {
        for preset in PPPCPreset.allCases where preset != .custom {
            let entries = PPPCPresetService.entries(for: preset, declaredServices: [.camera, .calendar, .bluetooth]).filter { $0.decision != nil }
            guard !entries.isEmpty else { continue }
            XCTAssertNoThrow(try generator.generatePPPCPayload(app: app(), entries: entries, payloadIdentifierPrefix: "x"), "\(preset.rawValue) must not generate an invalid payload")
        }
    }
}
