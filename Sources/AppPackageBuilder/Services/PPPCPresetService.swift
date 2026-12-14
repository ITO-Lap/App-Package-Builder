import Foundation

/// Builds the PPPC decisions for each preset from evidence in the app's own
/// Info.plist (`AppSignatureInfo.declaredPrivacyServices`). Pure and
/// side-effect free so it can be unit-tested without a view model.
///
/// None of the presets silently grants Full Disk Access, Accessibility,
/// Administrator Files or Apple Events. Those carry the highest risk and
/// have no usage-description evidence to justify a grant.
enum PPPCPresetService {

    /// Personal-data services where an undeclared request is a red flag, so
    /// Recommended denies them when the app declares no usage for them.
    static let personalDataServices: Set<PPPCService> = [
        .camera, .microphone, .calendar, .contacts, .photos, .bluetooth
    ]

    static func entries(for preset: PPPCPreset, declaredServices: [PPPCService]) -> [PPPCEntry] {
        let declared = Set(declaredServices)
        return PPPCService.allCases.map { service in
            PPPCEntry(service: service, decision: decision(for: service, preset: preset, declared: declared))
        }
    }

    static func decision(for service: PPPCService, preset: PPPCPreset, declared: Set<PPPCService>) -> PPPCDecision? {
        switch preset {
        case .custom:
            return nil

        case .securityFocused:
            return [.accessibility, .fullDiskAccess, .inputMonitoring, .screenRecording].contains(service) ? .deny : nil

        case .recommended:
            guard personalDataServices.contains(service) else { return nil }
            // Declared services stay unconfigured so macOS prompts the user as
            // designed; undeclared ones are denied.
            return declared.contains(service) ? nil : .deny

        case .minimalPrompts:
            switch service.capability {
            case .denyOnly:
                return nil
            case .denyOrStandardUserApprove:
                return .allowStandardUserToApprove
            case .allowOrDeny:
                // Apple Events needs a target app, so it can't be preset.
                guard service != .appleEvents, declared.contains(service) else { return nil }
                return .allow
            }
        }
    }
}
