import Foundation
import SwiftUI
import AppKit

enum ManagedSettingsTab: String, CaseIterable, Identifiable {
    case privacy = "Privacy (PPPC)"
    case notifications = "Notifications"
    case appUpdates = "App Updates"
    case systemExtensions = "System Extensions"
    case networkExtensions = "Network Extensions"
    case backgroundItems = "Background Items"
    case customPreferences = "Custom Preferences"
    case compliance = "Compliance"
    case assistant = "AI Assistant"
    case drift = "Drift & Updates"
    case review = "Review & Export"
    var id: String { rawValue }
}

enum PPPCPreset: String, CaseIterable, Identifiable {
    case recommended = "Recommended"
    case securityFocused = "Security Focused"
    case minimalPrompts = "Minimal Prompts"
    case custom = "Custom"
    var id: String { rawValue }
}

@MainActor
final class ManagedSettingsViewModel: ObservableObject {
    @Published var selectedTab: ManagedSettingsTab = .privacy
    @Published var appSignature: AppSignatureInfo?
    @Published var isInspecting = false
    @Published var inspectionError: String?

    @Published var pppcEntries: [PPPCEntry] = PPPCService.allCases.map { PPPCEntry(service: $0) }
    @Published var notificationSettings = NotificationSettings()
    @Published var notificationPreset: NotificationPreset = .custom
    /// Notifications and macOS Software Update payloads are opt-in. Without
    /// these, every export would silently carry default values the admin
    /// never chose (and Software Update is machine-wide, not app-scoped).
    @Published var includeNotificationsPayload = false
    @Published var includeSoftwareUpdatePayload = false
    @Published var thirdPartyUpdatePolicy: ThirdPartyUpdatePolicy = .managedByVendor
    @Published var softwareUpdateSettings = AppleSoftwareUpdateSettings()
    @Published var detectedSystemExtensions: [DetectedSystemExtension] = []
    @Published var systemExtensionApprovals: [String: SystemExtensionApprovalState] = [:]
    @Published var allowUserOverridesForExtensions = false
    @Published var detectedBackgroundItems: [DetectedBackgroundItem] = []
    @Published var managedLoginItemSelections: Set<String> = []
    @Published var customPreferences: [CustomPreferenceEntry] = []

    @Published var lastGeneratedProfileXML: String?
    @Published var lastExportError: String?
    @Published var lastExportedURL: URL?

    @Published var driftBaseline: ManagedSettingsSnapshot?
    @Published var driftComparedSnapshot: ManagedSettingsSnapshot?
    @Published var driftFindings: [DriftFinding] = []
    @Published var driftError: String?
    @Published var isScanningDrift = false
    @Published var lastDriftReportURL: URL?
    @Published var lastMDMExportURLs: [URL] = []
    /// Admin-written business justifications, keyed by `ComplianceItem.key`.
    @Published var justifications: [String: String] = [:]
    @Published var lastComplianceReportURL: URL?
    @Published var complianceError: String?

    private let inspectionService: AppInspectionServicing
    private let baselineStore: DriftBaselineStoring
    let generator = ProfileGeneratorService()
    let organizationIdentifierPrefix: String

    init(
        inspectionService: AppInspectionServicing = AppInspectionService(),
        organizationIdentifierPrefix: String = "com.AKVERMA.managedsettings",
        baselineStore: DriftBaselineStoring = DriftBaselineStore()
    ) {
        self.inspectionService = inspectionService
        self.organizationIdentifierPrefix = organizationIdentifierPrefix
        self.baselineStore = baselineStore
    }

    /// Derives the same kind of short, filesystem-safe app folder name New
    /// Package builds use (e.g. "slack", "opera") from the bundle
    /// identifier's last component, so Managed Settings exports land next to
    /// a matching package build under `<outputDirectory>/<appName>` — never
    /// invented, just the trailing label of a real, extracted bundle ID.
    var appFolderName: String {
        guard let bundleID = appSignature?.bundleIdentifier, let last = bundleID.split(separator: ".").last else {
            return (appSignature?.appName ?? "app").lowercased().replacingOccurrences(of: " ", with: "-")
        }
        return last.lowercased()
    }

    var payloadIdentifierPrefix: String {
        let token = appSignature?.bundleIdentifier ?? "unknown"
        return "\(organizationIdentifierPrefix).\(token)"
    }

    func chooseApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await inspect(appPath: url) }
    }

    func inspect(appPath: URL) async {
        isInspecting = true
        inspectionError = nil
        defer { isInspecting = false }
        do {
            let signature = try await inspectionService.inspectSignature(appPath: appPath)
            appSignature = signature
            detectedSystemExtensions = await inspectionService.detectSystemExtensions(appPath: appPath)
            detectedBackgroundItems = await inspectionService.detectBackgroundItems(appPath: appPath)
            pppcEntries = PPPCService.allCases.map { PPPCEntry(service: $0) }
            systemExtensionApprovals = [:]
            managedLoginItemSelections = []
            driftBaseline = signature.bundleIdentifier.flatMap { baselineStore.load(bundleIdentifier: $0) }
            driftComparedSnapshot = nil
            driftFindings = []
            driftError = nil
            lastDriftReportURL = nil
            justifications = [:]
            lastComplianceReportURL = nil
            complianceError = nil
        } catch {
            inspectionError = error.localizedDescription
            appSignature = nil
        }
    }

    // MARK: - Compliance

    func complianceReport() -> ComplianceReport? {
        guard let app = appSignature else { return nil }
        return ComplianceMapper.report(
            app: app,
            pppcEntries: pppcEntries,
            extensions: detectedSystemExtensions,
            approvedExtensionIDs: Set(systemExtensionApprovals.filter { $0.value == .allow }.map { $0.key }),
            backgroundItems: detectedBackgroundItems,
            managedItemIDs: managedLoginItemSelections,
            justifications: justifications
        )
    }

    func exportComplianceReport(to directory: URL) {
        complianceError = nil
        guard let report = complianceReport() else { return }
        let fileName = "\(report.bundleIdentifier ?? "app")-compliance-report.md"
        let destination = directory.appendingPathComponent(fileName)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            complianceError = "\(fileName) already exists at that location. Choose a different location or remove it first."
            return
        }
        do {
            try ComplianceReportFormatter.markdown(report).write(to: destination, atomically: true, encoding: .utf8)
            lastComplianceReportURL = destination
        } catch {
            complianceError = error.localizedDescription
        }
    }

    // MARK: - Lint and MDM export


    var lintHasErrors: Bool {
        lintCurrentProfile().contains { $0.severity == .error }
    }

    /// Lints the profile as it would be exported right now. Empty until at
    /// least one payload is configured.
    func lintCurrentProfile() -> [ProfileLintIssue] {
        let payloads = buildAllPayloads()
        guard !payloads.isEmpty else { return [] }

        var issues: [ProfileLintIssue] = []
        var successful: [[String: Any]] = []
        for payload in payloads {
            switch payload.result {
            case .success(let dictionary):
                successful.append(dictionary)
            case .failure(let error):
                issues.append(ProfileLintIssue(severity: .error, ruleID: "payload-failed", message: "\(payload.name) could not be generated: \(error.localizedDescription)", fix: "Fix it on its tab, then return here."))
            }
        }
        guard !successful.isEmpty else { return issues }

        do {
            let profile = try generator.combineIntoMobileconfig(payloads: successful, organizationIdentifier: payloadIdentifierPrefix, displayName: "Managed Settings: \(appSignature?.appName ?? "Application")")
            issues += ProfileLinter.lint(profile: profile)
        } catch {
            issues.append(ProfileLintIssue(severity: .error, ruleID: "profile-invalid", message: error.localizedDescription, fix: "Resolve the payload errors above."))
        }
        if let report = complianceReport() {
            for item in report.items where item.needsJustification {
                issues.append(ProfileLintIssue(severity: .warning, ruleID: "justification-missing", message: "\(item.subject) is silently granted without a recorded business justification.", fix: "Add one on the Compliance tab."))
            }
        }
        return issues.sorted { lhs, rhs in
            lhs.severity != rhs.severity ? lhs.severity > rhs.severity : lhs.ruleID < rhs.ruleID
        }
    }

    func exportForMDM(_ target: MDMExportTarget, to directory: URL) {
        lastExportError = nil
        lastMDMExportURLs = []
        guard let app = appSignature else { return }

        let payloads = buildAllPayloads()
        let successful = payloads.compactMap { try? $0.result.get() }
        guard !payloads.isEmpty, successful.count == payloads.count else {
            lastExportError = "Resolve all payload errors before exporting."
            return
        }
        let issues = lintCurrentProfile()
        guard !issues.contains(where: { $0.severity == .error }) else {
            lastExportError = "Fix the lint errors listed above before exporting."
            return
        }
        do {
            let profile = try generator.combineIntoMobileconfig(payloads: successful, organizationIdentifier: payloadIdentifierPrefix, displayName: "Managed Settings: \(app.appName)")
            lastMDMExportURLs = try MDMExportService().export(
                profile: profile,
                appName: app.appName,
                bundleIdentifier: app.bundleIdentifier ?? appFolderName,
                appVersion: app.shortVersion,
                target: target,
                lintIssues: issues,
                to: directory
            )
            lastExportedURL = lastMDMExportURLs.first?.deletingLastPathComponent()
        } catch {
            lastExportError = error.localizedDescription
        }
    }

    // MARK: - Drift & update impact

    /// The app's identity plus the settings currently configured on the other
    /// tabs. This is what gets saved as a baseline.
    func makeSnapshot() -> ManagedSettingsSnapshot? {
        guard let app = appSignature else { return nil }
        var configured: [String: String] = [:]
        for entry in pppcEntries {
            if let decision = entry.decision {
                configured[entry.service.tccServiceKey] = decision.rawValue
            }
        }
        return ManagedSettingsSnapshot(
            capturedAt: Date(),
            app: app,
            systemExtensions: detectedSystemExtensions,
            backgroundItems: detectedBackgroundItems,
            configuredPPPC: configured,
            approvedExtensionIdentifiers: detectedSystemExtensions
                .filter { systemExtensionApprovals[$0.identifier] == .allow }
                .map(\.identifier),
            managedBackgroundItemIDs: managedLoginItemSelections.sorted()
        )
    }

    func saveDriftBaseline() {
        driftError = nil
        guard let snapshot = makeSnapshot() else { return }
        do {
            try baselineStore.save(snapshot)
            driftBaseline = snapshot
            driftComparedSnapshot = nil
            driftFindings = []
        } catch {
            driftError = error.localizedDescription
        }
    }

    func rescanInstalledApplication() {
        guard let path = appSignature?.appPath else { return }
        Task { await compareWithApplication(at: URL(fileURLWithPath: path)) }
    }

    func chooseUpdatedApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.message = "Choose the updated version of the application to compare against the baseline."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await compareWithApplication(at: url) }
    }

    /// Scans `url` and diffs it against the saved baseline. The baseline's own
    /// configured settings are carried over so findings can say what the
    /// profile covers.
    func compareWithApplication(at url: URL) async {
        driftError = nil
        guard let baseline = driftBaseline else {
            driftError = "Save a baseline first, then compare an updated version against it."
            return
        }
        isScanningDrift = true
        defer { isScanningDrift = false }
        do {
            let signature = try await inspectionService.inspectSignature(appPath: url)
            let extensions = await inspectionService.detectSystemExtensions(appPath: url)
            let items = await inspectionService.detectBackgroundItems(appPath: url)
            let snapshot = ManagedSettingsSnapshot(
                capturedAt: Date(),
                app: signature,
                systemExtensions: extensions,
                backgroundItems: items,
                configuredPPPC: baseline.configuredPPPC,
                approvedExtensionIdentifiers: baseline.approvedExtensionIdentifiers,
                managedBackgroundItemIDs: baseline.managedBackgroundItemIDs
            )
            driftComparedSnapshot = snapshot
            driftFindings = DriftAnalyzer.analyze(baseline: baseline, current: snapshot)
        } catch {
            driftError = error.localizedDescription
            driftComparedSnapshot = nil
            driftFindings = []
        }
    }

    func exportDriftReport(to directory: URL) {
        driftError = nil
        guard let baseline = driftBaseline, let current = driftComparedSnapshot else { return }
        let fileName = "\(baseline.app.bundleIdentifier ?? "app")-drift-report.md"
        let destination = directory.appendingPathComponent(fileName)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            driftError = "\(fileName) already exists at that location. Choose a different location or remove it first."
            return
        }
        let report = DriftReportFormatter.markdown(baseline: baseline, current: current, findings: driftFindings)
        do {
            try report.write(to: destination, atomically: true, encoding: .utf8)
            lastDriftReportURL = destination
        } catch {
            driftError = error.localizedDescription
        }
    }

    // MARK: - Presets

    func applyPPPCPreset(_ preset: PPPCPreset) {
        guard preset != .custom else { return }
        pppcEntries = PPPCPresetService.entries(for: preset, declaredServices: appSignature?.declaredPrivacyServices ?? [])
    }

    /// Applies one AI suggestion the admin has accepted. Capability and
    /// policy checks already ran in `AISuggestionParser`.
    func applyAISuggestion(service: PPPCService, decision: PPPCDecision) {
        guard let index = pppcEntries.firstIndex(where: { $0.service == service }) else { return }
        pppcEntries[index].decision = decision
    }

    func applyNotificationPreset(_ preset: NotificationPreset) {
        notificationPreset = preset
        if let settings = preset.settings {
            notificationSettings = settings
            includeNotificationsPayload = true
        }
    }

    // MARK: - Conflict detection

    var pppcConflicts: [PPPCConflict] {
        generator.detectConflicts(in: pppcEntries)
    }

    // MARK: - Payload building (Review & Export)

    struct GeneratedPayload: Identifiable {
        let id = UUID()
        let name: String
        var result: Result<[String: Any], Error>
    }

    func buildAllPayloads() -> [GeneratedPayload] {
        guard let app = appSignature else { return [] }
        var payloads: [GeneratedPayload] = []

        let activePPPC = pppcEntries.filter { $0.decision != nil }
        if !activePPPC.isEmpty {
            payloads.append(GeneratedPayload(name: "PPPC", result: Result { try generator.generatePPPCPayload(app: app, entries: activePPPC, payloadIdentifierPrefix: payloadIdentifierPrefix) }))
        }

        if includeNotificationsPayload {
            payloads.append(GeneratedPayload(name: "Notifications", result: Result { try generator.generateNotificationsPayload(app: app, settings: notificationSettings, payloadIdentifierPrefix: payloadIdentifierPrefix) }))
        }

        if thirdPartyUpdatePolicy == .disableAutoUpdate || thirdPartyUpdatePolicy == .enableAutoUpdate {
            payloads.append(GeneratedPayload(name: "App Updates (3rd-party)", result: Result { try generator.generateThirdPartyUpdatePayload(app: app, policy: thirdPartyUpdatePolicy, payloadIdentifierPrefix: payloadIdentifierPrefix) }))
        }
        if includeSoftwareUpdatePayload {
            payloads.append(GeneratedPayload(name: "macOS Software Update", result: .success(generator.generateAppleSoftwareUpdatePayload(settings: softwareUpdateSettings, payloadIdentifierPrefix: payloadIdentifierPrefix))))
        }

        let approvedExtensions = detectedSystemExtensions.filter { systemExtensionApprovals[$0.identifier] == .allow }
        if !approvedExtensions.isEmpty {
            payloads.append(GeneratedPayload(name: "System/Network Extensions", result: Result { try generator.generateSystemExtensionPolicyPayload(extensions: approvedExtensions, allowUserOverrides: allowUserOverridesForExtensions, payloadIdentifierPrefix: payloadIdentifierPrefix) }))
        }

        let selectedItems = detectedBackgroundItems.filter { managedLoginItemSelections.contains($0.id) }
        if !selectedItems.isEmpty {
            let appName = appSignature?.appName ?? "application"
            let rules = selectedItems.map { item -> (type: ManagedLoginItemRuleType, value: String, comment: String) in
                // Login items are matched by bundle ID; launchd jobs and helpers by their label.
                let type: ManagedLoginItemRuleType = item.kind == .loginItem ? .bundleIdentifier : .label
                return (type: type, value: item.identifier, comment: "\(item.kind.rawValue) detected from \(appName)")
            }
            payloads.append(GeneratedPayload(name: "Background Items (Managed Login Items)", result: Result { try generator.generateManagedLoginItemsPayload(rules: rules, payloadIdentifierPrefix: payloadIdentifierPrefix) }))
        }

        if !customPreferences.isEmpty {
            payloads.append(GeneratedPayload(name: "Custom Preferences", result: Result { try generator.customPreferencesPayload(entries: customPreferences, payloadIdentifierPrefix: payloadIdentifierPrefix) }))
        }

        return payloads
    }

    func generateCombinedMobileconfig() -> Result<Data, Error> {
        let payloads = buildAllPayloads()
        let successful = payloads.compactMap { try? $0.result.get() }
        guard successful.count == payloads.count, !successful.isEmpty else {
            return .failure(ProfileGeneratorError.invalidPlist("Resolve all payload errors before exporting the combined profile."))
        }
        return Result {
            let combined = try generator.combineIntoMobileconfig(payloads: successful, organizationIdentifier: payloadIdentifierPrefix, displayName: "Managed Settings: \(appSignature?.appName ?? "Application")")
            return try generator.serializeToXML(combined)
        }
    }

    func exportCombinedProfile(to directory: URL) {
        lastExportError = nil
        switch generateCombinedMobileconfig() {
        case .failure(let error):
            lastExportError = error.localizedDescription
        case .success(let data):
            let fileName = "\(appSignature?.bundleIdentifier ?? "managed-settings")-ManagedSettings.mobileconfig"
            let destination = directory.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: destination.path) {
                lastExportError = "\(fileName) already exists at that location. Choose a different location or remove the existing file first."
                return
            }
            do {
                try data.write(to: destination)
                lastExportedURL = destination
                lastGeneratedProfileXML = String(data: data, encoding: .utf8)
            } catch {
                lastExportError = error.localizedDescription
            }
        }
    }

    func exportIndividualPayload(_ payload: GeneratedPayload, to directory: URL) {
        lastExportError = nil
        guard let dict = try? payload.result.get() else {
            lastExportError = "Cannot export \(payload.name): it has a validation error."
            return
        }
        do {
            let data = try generator.serializeToXML(dict)
            let safeName = payload.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: " ", with: "-")
            let destination = directory.appendingPathComponent("\(appSignature?.bundleIdentifier ?? "app")-\(safeName).plist")
            if FileManager.default.fileExists(atPath: destination.path) {
                lastExportError = "\(destination.lastPathComponent) already exists. Choose a different location or remove it first."
                return
            }
            try data.write(to: destination)
            lastExportedURL = destination
        } catch {
            lastExportError = error.localizedDescription
        }
    }
}
