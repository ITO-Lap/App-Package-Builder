import Foundation

struct AIPPPCSuggestion: Identifiable, Equatable {
    let id: UUID
    let service: PPPCService
    let decision: PPPCDecision
    /// 0...1, as reported by the model. It is a self-estimate, not a measured
    /// probability, and the UI labels it that way.
    let confidence: Double
    let evidence: [String]
    let rationale: String
    /// Set when policy allowed the suggestion but the admin should look twice.
    let policyNote: String?

    init(id: UUID = UUID(), service: PPPCService, decision: PPPCDecision, confidence: Double, evidence: [String], rationale: String, policyNote: String? = nil) {
        self.id = id
        self.service = service
        self.decision = decision
        self.confidence = confidence
        self.evidence = evidence
        self.rationale = rationale
        self.policyNote = policyNote
    }
}

struct AIRejectedSuggestion: Identifiable, Equatable {
    let id = UUID()
    let summary: String
    let reason: String
}

struct AISuggestionBatch: Equatable {
    var suggestions: [AIPPPCSuggestion]
    var rejected: [AIRejectedSuggestion]
}

enum AISuggestionMode {
    /// The model proposes changes from evidence about the app. Strictest rules.
    case recommendation
    /// The admin asked for a specific change in words. The admin's request is
    /// the evidence, so declared-usage checks are relaxed and high-risk
    /// grants are allowed with a warning instead of refused.
    case adminRequest
}

/// Turns raw model text into suggestions the app is willing to show. Every
/// rule here is deterministic; the model cannot talk its way past them.
enum AISuggestionParser {

    static func parse(
        _ text: String,
        mode: AISuggestionMode,
        declaredServices: [PPPCService]
    ) -> AISuggestionBatch {
        guard let root = jsonObject(in: text),
              let items = root["suggestions"] as? [[String: Any]] else {
            return AISuggestionBatch(
                suggestions: [],
                rejected: [AIRejectedSuggestion(summary: "Response", reason: "The model did not return the expected JSON structure.")]
            )
        }

        var accepted: [AIPPPCSuggestion] = []
        var rejected: [AIRejectedSuggestion] = []
        var seen = Set<PPPCService>()

        for item in items {
            let serviceText = (item["service"] as? String) ?? ""
            let decisionText = (item["decision"] as? String) ?? ""
            let summary = "\(serviceText.isEmpty ? "?" : serviceText) -> \(decisionText.isEmpty ? "?" : decisionText)"

            guard let service = resolveService(from: serviceText) else {
                rejected.append(AIRejectedSuggestion(summary: summary, reason: "Unknown permission."))
                continue
            }
            guard let decision = resolveDecision(from: decisionText) else {
                rejected.append(AIRejectedSuggestion(summary: summary, reason: "Unknown decision."))
                continue
            }
            if service.requiresTarget {
                rejected.append(AIRejectedSuggestion(summary: summary, reason: "Apple Events needs a target app, which must be set by hand."))
                continue
            }
            guard service.capability.supportedDecisions.contains(decision) else {
                rejected.append(AIRejectedSuggestion(summary: summary, reason: "A profile cannot do this for \(service.displayName): macOS only honours \(service.capability.supportedDecisions.map(\.rawValue).joined(separator: " or "))."))
                continue
            }
            guard !seen.contains(service) else {
                rejected.append(AIRejectedSuggestion(summary: summary, reason: "Duplicate suggestion for \(service.displayName)."))
                continue
            }

            let evidence = (item["evidence"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var policyNote: String?

            if decision == .allow {
                switch mode {
                case .recommendation:
                    if service.riskLevel >= .critical {
                        rejected.append(AIRejectedSuggestion(summary: summary, reason: "Critical-risk permissions are never granted by an AI suggestion. Decide this one yourself."))
                        continue
                    }
                    if !declaredServices.contains(service) {
                        rejected.append(AIRejectedSuggestion(summary: summary, reason: "The app does not declare \(service.displayName) usage in its Info.plist."))
                        continue
                    }
                    if evidence.isEmpty {
                        rejected.append(AIRejectedSuggestion(summary: summary, reason: "No evidence was given for allowing this."))
                        continue
                    }
                    if service.riskLevel >= .high {
                        policyNote = "Personal-data permission. Confirm users need it before accepting."
                    }
                case .adminRequest:
                    if service.riskLevel >= .high {
                        policyNote = "\(service.riskLevel.label)-risk silent grant. Add a business justification in the Compliance tab."
                    }
                }
            }

            seen.insert(service)
            let confidence = min(1, max(0, (item["confidence"] as? Double) ?? 0.5))
            accepted.append(AIPPPCSuggestion(
                service: service,
                decision: decision,
                confidence: confidence,
                evidence: evidence,
                rationale: ((item["rationale"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                policyNote: policyNote
            ))
        }
        return AISuggestionBatch(suggestions: accepted, rejected: rejected)
    }

    // MARK: - Parsing helpers

    static func resolveService(from text: String) -> PPPCService? {
        let needle = normalise(text)
        guard !needle.isEmpty else { return nil }
        return PPPCService.allCases.first { service in
            [service.rawValue, service.displayName, service.tccServiceKey, "kTCCService" + service.tccServiceKey]
                .contains { normalise($0) == needle }
        }
    }

    static func resolveDecision(from text: String) -> PPPCDecision? {
        switch normalise(text) {
        case "allow": return .allow
        case "deny": return .deny
        case "letuserapprove", "allowstandardusertoapprove", "allowstandarduser", "standarduserapprove", "userapprove":
            return .allowStandardUserToApprove
        default: return nil
        }
    }

    private static func normalise(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Pulls the outermost JSON object out of text that may be wrapped in
    /// prose or a code fence.
    static func jsonObject(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        let slice = String(text[start...end])
        return (try? JSONSerialization.jsonObject(with: Data(slice.utf8))) as? [String: Any]
    }
}
