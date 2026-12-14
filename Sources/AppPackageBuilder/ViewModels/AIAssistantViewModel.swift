import Foundation
import SwiftUI
import AppKit

@MainActor
final class AIAssistantViewModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case recommend = "Recommend"
        case describe = "Describe a Change"
        case troubleshoot = "Troubleshoot"
        case updateImpact = "Update Impact"
        case telemetry = "Device Telemetry"
        case audit = "Audit Log"
        var id: String { rawValue }
    }

    // Settings
    @Published var isEnabled: Bool
    @Published var model: String
    @Published var apiKeyInput = ""
    @Published private(set) var hasSavedKey: Bool
    @Published var settingsMessage: String?

    // Work
    @Published var mode: Mode = .recommend
    @Published var isWorking = false
    @Published var errorMessage: String?
    @Published var batch: AISuggestionBatch?
    @Published var outboundPreview: AIOutboundPreview?
    @Published var requestText = ""
    @Published var symptomText = ""
    @Published var logText = ""
    @Published var troubleshootingFindings: [TroubleshootingFinding] = []
    @Published var aiReport: AITroubleshootingReport?
    @Published var driftSummary: AIDriftSummary?
    @Published var telemetry: TCCTelemetry?
    @Published var telemetryFindings: [TelemetryFinding] = []
    @Published var auditEvents: [AIAuditEvent] = []

    private let defaults: UserDefaults
    private let keyStore: AIKeyStore
    private let audit: AIAuditLogging
    private let makeClient: (String, String) -> LLMClient

    init(
        defaults: UserDefaults = .standard,
        keyStore: AIKeyStore = AIKeyStore(),
        audit: AIAuditLogging = AIAuditLog(),
        makeClient: @escaping (String, String) -> LLMClient = { key, model in AnthropicClient(apiKey: key, model: model) }
    ) {
        let configuration = AIConfiguration.load(from: defaults)
        self.defaults = defaults
        self.keyStore = keyStore
        self.audit = audit
        self.makeClient = makeClient
        self.isEnabled = configuration.isEnabled
        self.model = configuration.model
        self.hasSavedKey = keyStore.load() != nil
    }

    var isReady: Bool { isEnabled && hasSavedKey }

    // MARK: - Settings

    func saveSettings() {
        settingsMessage = nil
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        model = trimmedModel.isEmpty ? AIConfiguration.defaultModel : trimmedModel
        AIConfiguration(isEnabled: isEnabled, model: model).save(to: defaults)
        let key = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            do {
                try keyStore.save(key)
                apiKeyInput = ""
            } catch {
                settingsMessage = error.localizedDescription
                return
            }
        }
        hasSavedKey = keyStore.load() != nil
        settingsMessage = "Saved."
    }

    func removeKey() {
        do {
            try keyStore.delete()
            hasSavedKey = false
            settingsMessage = "API key removed."
        } catch {
            settingsMessage = error.localizedDescription
        }
    }

    private func makeService() throws -> AIAssistantService {
        guard isEnabled else { throw AIAssistantError.disabled }
        guard let key = keyStore.load() else { throw LLMError.missingAPIKey }
        return AIAssistantService(client: makeClient(key, model), audit: audit, model: model)
    }

    private func preview(_ result: RedactionResult) {
        outboundPreview = AIOutboundPreview(text: result.text, redactionCounts: result.counts)
    }

    // MARK: - Recommend (feature 1)

    func showRecommendationPreview(context: ManagedSettingsViewModel) {
        guard let app = context.appSignature else { return }
        preview(AIAssistantService.recommendationPrompt(app: app, extensions: context.detectedSystemExtensions, items: context.detectedBackgroundItems).user)
    }

    func recommend(context: ManagedSettingsViewModel) {
        guard let app = context.appSignature else { return }
        run {
            let service = try self.makeService()
            self.preview(AIAssistantService.recommendationPrompt(app: app, extensions: context.detectedSystemExtensions, items: context.detectedBackgroundItems).user)
            self.batch = try await service.recommend(app: app, extensions: context.detectedSystemExtensions, items: context.detectedBackgroundItems)
        }
    }

    // MARK: - Describe a change (feature 3)

    func showRequestPreview(context: ManagedSettingsViewModel) {
        guard let app = context.appSignature else { return }
        preview(AIAssistantService.adminRequestPrompt(request: requestText, app: app, entries: context.pppcEntries).user)
    }

    func applyRequest(context: ManagedSettingsViewModel) {
        guard let app = context.appSignature else { return }
        let request = requestText
        run {
            let service = try self.makeService()
            self.preview(AIAssistantService.adminRequestPrompt(request: request, app: app, entries: context.pppcEntries).user)
            self.batch = try await service.applyRequest(request, app: app, entries: context.pppcEntries)
        }
    }

    // MARK: - Accept / reject (human review)

    func accept(_ suggestion: AIPPPCSuggestion, into context: ManagedSettingsViewModel) {
        context.applyAISuggestion(service: suggestion.service, decision: suggestion.decision)
        record(.accepted, suggestion, context)
        batch?.suggestions.removeAll { $0.id == suggestion.id }
    }

    func reject(_ suggestion: AIPPPCSuggestion, context: ManagedSettingsViewModel) {
        record(.rejected, suggestion, context)
        batch?.suggestions.removeAll { $0.id == suggestion.id }
    }

    func acceptAll(into context: ManagedSettingsViewModel) {
        for suggestion in batch?.suggestions ?? [] { accept(suggestion, into: context) }
    }

    private func record(_ kind: AIAuditEvent.Kind, _ suggestion: AIPPPCSuggestion, _ context: ManagedSettingsViewModel) {
        audit.record(AIAuditEvent(
            timestamp: Date(), kind: kind, feature: "pppc-review",
            appBundleIdentifier: context.appSignature?.bundleIdentifier, model: nil,
            detail: "\(suggestion.service.rawValue) -> \(suggestion.decision.rawValue) by admin",
            promptSHA256: nil, redactionCount: nil
        ))
    }

    // MARK: - Troubleshoot (feature 9)

    /// Runs the checks that need no model.
    func runChecks(context: ManagedSettingsViewModel) {
        guard let app = context.appSignature else { return }
        troubleshootingFindings = TroubleshootingChecks.run(
            symptom: symptomText, app: app, entries: context.pppcEntries, events: TCCLogParser.parse(logText)
        )
    }

    func showTroubleshootingPreview(context: ManagedSettingsViewModel) {
        guard let app = context.appSignature else { return }
        runChecks(context: context)
        preview(AIAssistantService.troubleshootingPrompt(symptom: symptomText, logExcerpt: logText, app: app, entries: context.pppcEntries, established: troubleshootingFindings).user)
    }

    func troubleshoot(context: ManagedSettingsViewModel) {
        guard let app = context.appSignature else { return }
        runChecks(context: context)
        let symptom = symptomText
        let log = logText
        let facts = troubleshootingFindings
        run {
            let service = try self.makeService()
            self.preview(AIAssistantService.troubleshootingPrompt(symptom: symptom, logExcerpt: log, app: app, entries: context.pppcEntries, established: facts).user)
            self.aiReport = try await service.troubleshoot(symptom: symptom, logExcerpt: log, app: app, entries: context.pppcEntries, established: facts)
        }
    }

    // MARK: - Update impact summary

    private func driftInputs(_ context: ManagedSettingsViewModel) -> (app: AppSignatureInfo, baseline: String?, current: String?, findings: [DriftFinding])? {
        guard let app = context.appSignature, !context.driftFindings.isEmpty else { return nil }
        return (app, context.driftBaseline?.app.shortVersion, context.driftComparedSnapshot?.app.shortVersion, context.driftFindings)
    }

    func showDriftPreview(context: ManagedSettingsViewModel) {
        guard let input = driftInputs(context) else { return }
        preview(AIAssistantService.driftPrompt(app: input.app, baselineVersion: input.baseline, currentVersion: input.current, findings: input.findings).user)
    }

    func summarizeDrift(context: ManagedSettingsViewModel) {
        guard let input = driftInputs(context) else { return }
        run {
            let service = try self.makeService()
            self.preview(AIAssistantService.driftPrompt(app: input.app, baselineVersion: input.baseline, currentVersion: input.current, findings: input.findings).user)
            self.driftSummary = try await service.summarizeDrift(app: input.app, baselineVersion: input.baseline, currentVersion: input.current, findings: input.findings)
        }
    }

    // MARK: - Telemetry (feature 4)

    func chooseTelemetryFiles(context: ManagedSettingsViewModel) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose exported tccd log files, one per device."
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        importTelemetry(urls: panel.urls, context: context)
    }

    /// Reads each file, keeps only counts keyed by a hashed device label, and
    /// discards the raw text.
    func importTelemetry(urls: [URL], context: ManagedSettingsViewModel) {
        errorMessage = nil
        var devices: [(deviceID: String, events: [TCCEvent])] = []
        var unreadable: [String] = []
        for url in urls {
            guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
                unreadable.append(url.lastPathComponent)
                continue
            }
            devices.append((TCCTelemetryAnalyzer.pseudonym(forDeviceLabel: url.lastPathComponent), TCCLogParser.parse(text)))
        }
        let result = TCCTelemetryAnalyzer.aggregate(devices)
        telemetry = result
        if let bundleID = context.appSignature?.bundleIdentifier {
            telemetryFindings = TCCTelemetryAnalyzer.findings(for: bundleID, entries: context.pppcEntries, telemetry: result)
        }
        if !unreadable.isEmpty {
            errorMessage = "Could not read: \(unreadable.joined(separator: ", "))"
        } else if result.stats.isEmpty {
            errorMessage = "No tccd permission events were found in those files."
        }
    }

    func refreshTelemetryFindings(context: ManagedSettingsViewModel) {
        guard let telemetry, let bundleID = context.appSignature?.bundleIdentifier else { return }
        telemetryFindings = TCCTelemetryAnalyzer.findings(for: bundleID, entries: context.pppcEntries, telemetry: telemetry)
    }

    // MARK: - Audit

    func refreshAudit() {
        auditEvents = audit.recentEvents(limit: 100)
    }

    // MARK: - Plumbing

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        Task {
            do {
                try await work()
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.isWorking = false
        }
    }
}
