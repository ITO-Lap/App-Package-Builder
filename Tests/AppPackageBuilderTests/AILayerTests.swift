import XCTest
@testable import AppPackageBuilder

private final class InMemoryKeychain: KeychainStoring {
    var values: [String: String] = [:]
    func setSecret(_ value: String, account: String) throws { values[account] = value }
    func getSecret(account: String) throws -> String? { values[account] }
    func deleteSecret(account: String) throws { values.removeValue(forKey: account) }
}

private final class RecordingAudit: AIAuditLogging {
    var events: [AIAuditEvent] = []
    func record(_ event: AIAuditEvent) { events.append(event) }
    func recentEvents(limit: Int) -> [AIAuditEvent] { Array(events.suffix(limit)) }
}

private struct StubClient: LLMClient {
    let reply: String
    var captured: CapturedPrompt?

    final class CapturedPrompt { var system = ""; var user = "" }

    func complete(system: String, user: String, maxTokens: Int) async throws -> LLMResponse {
        captured?.system = system
        captured?.user = user
        return LLMResponse(text: reply, model: "stub-model")
    }
}

private func makeApp(declared: [PPPCService] = []) -> AppSignatureInfo {
    var app = AppSignatureInfo(
        appPath: "/Applications/Zoom.app",
        appName: "Zoom",
        bundleIdentifier: "us.zoom.xos",
        teamIdentifier: "BJ4HAAB9B3",
        codeRequirement: "identifier \"us.zoom.xos\"",
        executablePath: nil,
        isSigned: true,
        isNotarized: true
    )
    app.declaredPrivacyServices = declared
    return app
}

// MARK: - Redaction

final class PromptRedactorTests: XCTestCase {
    func testRedactsCommonIdentifiers() {
        let input = """
        user jane.doe@zinnia.com ran /Users/jane/Library/App at 10.20.30.40 mac aa:bb:cc:dd:ee:ff \
        id 123E4567-E89B-12D3-A456-426614174000 Serial Number: C02ABC123DEF Authorization: Bearer abcdefghijklmnop1234 host mbp-jane.local
        """
        let result = PromptRedactor.redact(input)
        for secret in ["jane.doe@zinnia.com", "/Users/jane", "10.20.30.40", "aa:bb:cc:dd:ee:ff", "123E4567", "C02ABC123DEF", "abcdefghijklmnop1234", "mbp-jane.local"] {
            XCTAssertFalse(result.text.contains(secret), "\(secret) leaked")
        }
        XCTAssertTrue(result.text.contains("/Users/[USER]/Library/App"))
        XCTAssertGreaterThanOrEqual(result.total, 8)
    }

    func testLeavesBundleIdentifiersAndFourPartVersionsAlone() {
        let result = PromptRedactor.redact("us.zoom.xos version 125.0.6422.113 team BJ4HAAB9B3")
        XCTAssertEqual(result.text, "us.zoom.xos version 125.0.6422.113 team BJ4HAAB9B3")
        XCTAssertEqual(result.total, 0)
    }

    func testTruncationKeepsTheEndOfTheLog() {
        let text = String(repeating: "a", count: 100) + "END"
        let result = PromptRedactor.redactAndTruncate(text, maxCharacters: 10)
        XCTAssertEqual(result.text.count, 10)
        XCTAssertTrue(result.text.hasSuffix("END"))
    }
}

// MARK: - Suggestion policy

final class AISuggestionParserTests: XCTestCase {
    private func json(_ items: String) -> String { "{\"suggestions\":[\(items)]}" }

    func testCameraAllowIsRejectedBecauseAProfileCannotDoIt() {
        let batch = AISuggestionParser.parse(json(#"{"service":"camera","decision":"Allow","confidence":0.9,"evidence":["declares camera"],"rationale":"x"}"#), mode: .recommendation, declaredServices: [.camera])
        XCTAssertTrue(batch.suggestions.isEmpty)
        XCTAssertEqual(batch.rejected.count, 1)
    }

    func testScreenRecordingStandardUserApproveIsAccepted() {
        let batch = AISuggestionParser.parse(json(#"{"service":"screenRecording","decision":"Let User Approve","confidence":0.7,"evidence":["conferencing app"],"rationale":"x"}"#), mode: .recommendation, declaredServices: [])
        XCTAssertEqual(batch.suggestions.first?.decision, .allowStandardUserToApprove)
    }

    func testRecommendationNeverAllowsCriticalServices() {
        let batch = AISuggestionParser.parse(json(#"{"service":"fullDiskAccess","decision":"Allow","confidence":0.9,"evidence":["a"],"rationale":"x"}"#), mode: .recommendation, declaredServices: [])
        XCTAssertTrue(batch.suggestions.isEmpty)
    }

    func testAdminRequestMayAllowCriticalButCarriesAWarning() {
        let batch = AISuggestionParser.parse(json(#"{"service":"fullDiskAccess","decision":"Allow","confidence":0.9,"evidence":[],"rationale":"admin asked"}"#), mode: .adminRequest, declaredServices: [])
        XCTAssertEqual(batch.suggestions.count, 1)
        XCTAssertNotNil(batch.suggestions.first?.policyNote)
    }

    func testAllowNeedsDeclaredUsageAndEvidenceInRecommendationMode() {
        let item = #"{"service":"bluetooth","decision":"Allow","confidence":0.6,"evidence":["declares bluetooth"],"rationale":"x"}"#
        XCTAssertTrue(AISuggestionParser.parse(json(item), mode: .recommendation, declaredServices: []).suggestions.isEmpty)
        XCTAssertEqual(AISuggestionParser.parse(json(item), mode: .recommendation, declaredServices: [.bluetooth]).suggestions.count, 1)
        let noEvidence = #"{"service":"bluetooth","decision":"Allow","confidence":0.6,"evidence":[],"rationale":"x"}"#
        XCTAssertTrue(AISuggestionParser.parse(json(noEvidence), mode: .recommendation, declaredServices: [.bluetooth]).suggestions.isEmpty)
    }

    func testUnknownServiceAppleEventsAndDuplicatesAreRejected() {
        let items = [
            #"{"service":"teleportation","decision":"Deny","confidence":1,"evidence":[],"rationale":""}"#,
            #"{"service":"appleEvents","decision":"Deny","confidence":1,"evidence":[],"rationale":""}"#,
            #"{"service":"camera","decision":"Deny","confidence":1,"evidence":[],"rationale":""}"#,
            #"{"service":"Camera","decision":"deny","confidence":1,"evidence":[],"rationale":""}"#
        ].joined(separator: ",")
        let batch = AISuggestionParser.parse(json(items), mode: .recommendation, declaredServices: [])
        XCTAssertEqual(batch.suggestions.map(\.service), [.camera])
        XCTAssertEqual(batch.rejected.count, 3)
    }

    func testCodeFencedJSONAndConfidenceClamping() {
        let text = "Here you go:\n```json\n" + json(#"{"service":"microphone","decision":"Deny","confidence":1.7,"evidence":["x"],"rationale":"y"}"#) + "\n```"
        let batch = AISuggestionParser.parse(text, mode: .recommendation, declaredServices: [])
        XCTAssertEqual(batch.suggestions.first?.confidence, 1.0)
    }

    func testGarbageProducesNoSuggestions() {
        let batch = AISuggestionParser.parse("I cannot help with that.", mode: .recommendation, declaredServices: [])
        XCTAssertTrue(batch.suggestions.isEmpty)
        XCTAssertEqual(batch.rejected.count, 1)
    }
}

// MARK: - Client and service

final class AnthropicClientTests: XCTestCase {
    func testRequestCarriesKeyVersionAndBody() throws {
        let client = AnthropicClient(apiKey: "test-key-123", model: "claude-sonnet-5-5")
        let request = try client.makeRequest(system: "sys", user: "usr", maxTokens: 50)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "test-key-123")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "claude-sonnet-5-5")
        XCTAssertEqual(body["system"] as? String, "sys")
        XCTAssertEqual(body["max_tokens"] as? Int, 50)
    }

    func testEmptyKeyIsRefused() {
        XCTAssertThrowsError(try AnthropicClient(apiKey: "").makeRequest(system: "", user: "", maxTokens: 1))
    }

    func testParsesTextBlocksAndSurfacesHTTPErrorsWithoutTheKey() throws {
        let ok = Data(#"{"model":"m","content":[{"type":"text","text":"hello"},{"type":"tool_use"}]}"#.utf8)
        XCTAssertEqual(try AnthropicClient.parse(data: ok, status: 200, fallbackModel: "x").text, "hello")

        let failure = Data(#"{"error":{"message":"invalid x-api-key"}}"#.utf8)
        XCTAssertThrowsError(try AnthropicClient.parse(data: failure, status: 401, fallbackModel: "x")) { error in
            XCTAssertEqual(error as? LLMError, .http(status: 401, message: "invalid x-api-key"))
        }
    }

    func testKeyStoreRoundTrip() throws {
        let store = AIKeyStore(keychain: InMemoryKeychain())
        XCTAssertNil(store.load())
        try store.save("  secret  ")
        XCTAssertEqual(store.load(), "secret")
        try store.delete()
        XCTAssertNil(store.load())
    }
}

final class AIAssistantServiceTests: XCTestCase {
    func testRecommendationSendsRedactedMetadataOnlyAndAuditsEverything() async throws {
        let captured = StubClient.CapturedPrompt()
        let reply = #"{"suggestions":[{"service":"camera","decision":"Deny","confidence":0.8,"evidence":["no NSCameraUsageDescription"],"rationale":"undeclared"}]}"#
        var client = StubClient(reply: reply)
        client.captured = captured
        let audit = RecordingAudit()
        let service = AIAssistantService(client: client, audit: audit, model: "stub-model")

        let batch = try await service.recommend(app: makeApp(declared: [.microphone]), extensions: [], items: [])

        XCTAssertEqual(batch.suggestions.first?.service, .camera)
        XCTAssertTrue(captured.user.contains("us.zoom.xos"))
        XCTAssertTrue(captured.user.contains("microphone"))
        XCTAssertFalse(captured.user.contains("/Applications/Zoom.app"), "install path must not be sent")
        XCTAssertEqual(audit.events.first?.kind, .request)
        XCTAssertNotNil(audit.events.first?.promptSHA256)
        XCTAssertTrue(audit.events.contains { $0.kind == .suggestion })
    }

    func testAdminRequestIsRedactedBeforeSending() async throws {
        let captured = StubClient.CapturedPrompt()
        var client = StubClient(reply: #"{"suggestions":[]}"#)
        client.captured = captured
        let service = AIAssistantService(client: client, audit: RecordingAudit(), model: "m")
        _ = try await service.applyRequest("block camera for jane@zinnia.com on 10.1.2.3", app: makeApp(), entries: [])
        XCTAssertFalse(captured.user.contains("jane@zinnia.com"))
        XCTAssertFalse(captured.user.contains("10.1.2.3"))
    }

    func testEmptyRequestIsRejectedWithoutCallingTheModel() async {
        let service = AIAssistantService(client: StubClient(reply: ""), audit: RecordingAudit(), model: "m")
        do {
            _ = try await service.applyRequest("   ", app: makeApp(), entries: [])
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is AIAssistantError)
        }
    }

    func testTroubleshootingParsesCausesAndLogsAreRedactedAndTruncated() async throws {
        let captured = StubClient.CapturedPrompt()
        var client = StubClient(reply: #"{"summary":"s","causes":[{"cause":"c","evidence":"e","confidence":0.4}],"checks":["check one"]}"#)
        client.captured = captured
        let service = AIAssistantService(client: client, audit: RecordingAudit(), model: "m")
        let log = String(repeating: "x", count: 20000) + " user bob@corp.com"
        let report = try await service.troubleshoot(symptom: "Zoom cannot share screen", logExcerpt: log, app: makeApp(), entries: [], established: [])
        XCTAssertEqual(report.causes.first?.cause, "c")
        XCTAssertEqual(report.checks, ["check one"])
        XCTAssertFalse(captured.user.contains("bob@corp.com"))
        XCTAssertLessThan(captured.user.count, 9000)
    }

    func testAuditLogRoundTripsAndStoresNoPromptText() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ai-audit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        let log = AIAuditLog(fileURL: url)
        log.record(AIAuditEvent(timestamp: Date(), kind: .request, feature: "f", appBundleIdentifier: "a.b", model: "m", detail: "d", promptSHA256: AIHash.sha256("secret prompt"), redactionCount: 2))
        log.record(AIAuditEvent(timestamp: Date(), kind: .accepted, feature: "f", appBundleIdentifier: "a.b", model: nil, detail: "camera -> Deny", promptSHA256: nil, redactionCount: nil))
        let events = log.recentEvents(limit: 10)
        XCTAssertEqual(events.map(\.kind), [.accepted, .request])
        let raw = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(raw.contains("secret prompt"))
    }
}

// MARK: - Telemetry and troubleshooting

final class TCCTelemetryTests: XCTestCase {
    private let sample = """
    2026-01-05 10:00:00.1+0000 tccd: [com.apple.TCC:access] AUTHREQ_PROMPTING: msgID=1.1, service=kTCCServiceScreenCapture, subject=Sub:{us.zoom.xos}Resp:{TCCDProcess: identifier=us.zoom.xos}
    2026-01-05 10:00:05.1+0000 tccd: [com.apple.TCC:access] AUTHREQ_RESULT: msgID=1.1, authValue=0, authReason=2, service=kTCCServiceScreenCapture, identifier=us.zoom.xos
    2026-01-05 10:01:00.1+0000 tccd: [com.apple.TCC:access] AUTHREQ_RESULT: msgID=2.1, authValue=2, service=kTCCServiceCamera, identifier=us.zoom.xos
    2026-01-05 10:02:00.1+0000 kernel: unrelated line service=kTCCServiceCamera
    """

    func testParserReadsPromptsAndResultsAndIgnoresOtherLines() {
        let events = TCCLogParser.parse(sample)
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0].kind, .prompting)
        XCTAssertEqual(events[0].service, .screenRecording)
        XCTAssertEqual(events[1].kind, .denied)
        XCTAssertEqual(events[2].kind, .allowed)
        XCTAssertTrue(events.allSatisfy { $0.client == "us.zoom.xos" })
    }

    func testAggregationCountsDevicesAndFindingsMatchTheProfile() {
        let events = TCCLogParser.parse(sample)
        let telemetry = TCCTelemetryAnalyzer.aggregate([("aaaa", events), ("bbbb", events), ("cccc", [])])
        XCTAssertEqual(telemetry.devicesImported, 3)
        let screen = telemetry.stats.first { $0.service == .screenRecording }
        XCTAssertEqual(screen?.deviceIDs.count, 2)

        let noRule = TCCTelemetryAnalyzer.findings(for: "us.zoom.xos", entries: [], telemetry: telemetry)
        XCTAssertTrue(noRule.contains { $0.title.contains("Screen Recording") && $0.detail.contains("cannot allow") })

        let allowRule = [PPPCEntry(service: .screenRecording, decision: .allow)]
        let withAllow = TCCTelemetryAnalyzer.findings(for: "us.zoom.xos", entries: allowRule, telemetry: telemetry)
        XCTAssertTrue(withAllow.contains { $0.severity == .warning && $0.detail.contains("code requirement") })
    }

    func testPseudonymIsStableAndHidesTheName() {
        let a = TCCTelemetryAnalyzer.pseudonym(forDeviceLabel: "janes-macbook.log")
        XCTAssertEqual(a, TCCTelemetryAnalyzer.pseudonym(forDeviceLabel: "janes-macbook.log"))
        XCTAssertFalse(a.contains("jane"))
        XCTAssertEqual(a.count, 8)
    }
}

final class TroubleshootingChecksTests: XCTestCase {
    func testSymptomMapsToScreenRecordingAndExplainsTheLimit() {
        XCTAssertEqual(TroubleshootingChecks.suspectedServices(in: "Zoom can't share screen after update"), [.screenRecording])
        let findings = TroubleshootingChecks.run(symptom: "Zoom can't share screen after update", app: makeApp(), entries: [PPPCEntry(service: .screenRecording)], events: [])
        XCTAssertTrue(findings.contains { $0.title.contains("Screen Recording") && $0.detail.contains("cannot silently allow") })
    }

    func testCameraSymptomExplainsProfilesCannotGrantIt() {
        let findings = TroubleshootingChecks.run(symptom: "webcam not working", app: makeApp(), entries: [], events: [])
        XCTAssertTrue(findings.contains { $0.title.contains("cannot grant") })
    }

    func testPromptedDespiteAllowRuleIsFlaggedFromLogEvents() {
        let events = [TCCEvent(client: "us.zoom.xos", service: .bluetooth, rawService: "BluetoothAlways", kind: .prompting)]
        let findings = TroubleshootingChecks.run(symptom: "", app: makeApp(), entries: [PPPCEntry(service: .bluetooth, decision: .allow)], events: events)
        XCTAssertTrue(findings.contains { $0.title.contains("prompted despite an Allow rule") })
    }

    func testUnsignedAppIsCalledOut() {
        let unsigned = AppSignatureInfo(appPath: "/x.app", appName: "X", bundleIdentifier: "x", teamIdentifier: nil, codeRequirement: nil, executablePath: nil, isSigned: false, isNotarized: false)
        let findings = TroubleshootingChecks.run(symptom: "", app: unsigned, entries: [], events: [])
        XCTAssertTrue(findings.contains { $0.title == "App is not signed" })
    }
}
