import Foundation

struct TroubleshootingFinding: Identifiable, Equatable {
    let title: String
    let detail: String
    var id: String { title }
}

/// Checks that need no language model: they compare the symptom, the profile
/// and any `tccd` events. The AI copilot receives these as established facts.
enum TroubleshootingChecks {

    /// Words a user might use, mapped to the permission they usually point at.
    /// Heuristic: a keyword hit is a hint to check that permission, not a diagnosis.
    private static let keywordMap: [(keywords: [String], service: PPPCService)] = [
        (["screen share", "share screen", "share my screen", "screen record", "screen capture", "screenshot", "black screen"], .screenRecording),
        (["camera", "webcam", "video call"], .camera),
        (["microphone", "mic ", "mic.", "audio input", "can't hear me", "cannot hear me"], .microphone),
        (["keyboard shortcut", "hotkey", "global shortcut", "keystroke"], .inputMonitoring),
        (["accessib", "control other app", "automation"], .accessibility),
        (["full disk", "protected folder", "operation not permitted", "permission denied"], .fullDiskAccess),
        (["bluetooth"], .bluetooth),
        (["contacts", "address book"], .contacts),
        (["calendar"], .calendar),
        (["photos"], .photos),
        (["desktop folder"], .desktopFolder),
        (["documents folder"], .documentsFolder),
        (["downloads folder"], .downloadsFolder)
    ]

    static func suspectedServices(in symptom: String) -> [PPPCService] {
        let text = symptom.lowercased()
        var result: [PPPCService] = []
        for entry in keywordMap where entry.keywords.contains(where: { text.contains($0) }) {
            if !result.contains(entry.service) { result.append(entry.service) }
        }
        return result
    }

    static func run(
        symptom: String,
        app: AppSignatureInfo,
        entries: [PPPCEntry],
        events: [TCCEvent]
    ) -> [TroubleshootingFinding] {
        var out: [TroubleshootingFinding] = []
        let bundleID = app.bundleIdentifier

        if !app.isSigned {
            out.append(TroubleshootingFinding(title: "App is not signed", detail: "A PPPC rule needs a code requirement from a signed app, so none of this profile's privacy rules can apply to it."))
        }
        if app.codeRequirement == nil && app.isSigned {
            out.append(TroubleshootingFinding(title: "No code requirement was extracted", detail: "Without it a PPPC rule cannot be written for this app."))
        }

        for service in suspectedServices(in: symptom) {
            let decision = entries.first { $0.service == service }?.decision
            switch (service.capability, decision) {
            case (.denyOnly, _):
                out.append(TroubleshootingFinding(title: "\(service.displayName): a profile cannot grant it", detail: "macOS always asks the user for \(service.displayName); a profile can only deny it. A prompt on first use is expected, and a user who answered No must re-enable it in System Settings."))
            case (.denyOrStandardUserApprove, .allowStandardUserToApprove?):
                out.append(TroubleshootingFinding(title: "\(service.displayName): standard users can approve, but must still be prompted", detail: "The rule only lets non-admin users approve the prompt. The user still has to approve it once."))
            case (.denyOrStandardUserApprove, nil), (.denyOrStandardUserApprove, .deny?):
                out.append(TroubleshootingFinding(title: "\(service.displayName): \(decision == nil ? "no rule" : "denied") in the profile", detail: "A profile cannot silently allow \(service.displayName). Without the standard-user-approve rule, a non-admin user cannot approve the prompt and will be stuck."))
            case (_, nil):
                out.append(TroubleshootingFinding(title: "\(service.displayName): no rule in the profile", detail: "The symptom points at \(service.displayName), but this profile has no rule for it."))
            case (_, .deny?):
                out.append(TroubleshootingFinding(title: "\(service.displayName): the profile denies it", detail: "A deny rule blocks the access the symptom describes. Remove or change the rule if the access is intended."))
            case (_, .allow?):
                out.append(TroubleshootingFinding(title: "\(service.displayName): the profile allows it", detail: "The rule exists, so look at delivery: is the profile installed on this Mac in the system scope, does its code requirement match the installed app version, and has the Team ID changed?"))
            default:
                break
            }
        }

        if let bundleID {
            let ours = events.filter { $0.client == bundleID }
            for service in Set(ours.compactMap(\.service)) {
                let prompts = ours.filter { $0.service == service && $0.kind == .prompting }.count
                let denied = ours.filter { $0.service == service && $0.kind == .denied }.count
                let decision = entries.first { $0.service == service }?.decision
                if prompts > 0 && decision == .allow {
                    out.append(TroubleshootingFinding(title: "\(service.displayName): prompted despite an Allow rule", detail: "The log shows \(prompts) prompt(s) for \(service.displayName) although this profile allows it. Check the code requirement, the Team ID and that the profile is installed."))
                }
                if denied > 0 && decision == nil {
                    out.append(TroubleshootingFinding(title: "\(service.displayName): denied with no rule in the profile", detail: "The log shows \(denied) denial(s). That is a user or earlier-profile decision, not this profile."))
                }
            }
        }
        return out
    }
}
