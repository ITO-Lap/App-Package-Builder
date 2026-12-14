import Foundation

/// A point-in-time record of an application's identity plus the Managed
/// Settings that were configured for it. Saved as the baseline that later
/// app versions are compared against.
struct ManagedSettingsSnapshot: Codable, Equatable {
    var capturedAt: Date
    var app: AppSignatureInfo
    var systemExtensions: [DetectedSystemExtension]
    var backgroundItems: [DetectedBackgroundItem]
    /// TCC service key to decision label, e.g. `"ScreenCapture": "Deny"`.
    var configuredPPPC: [String: String]
    var approvedExtensionIdentifiers: [String]
    var managedBackgroundItemIDs: [String]
}

enum DriftSeverity: Int, Comparable, Codable {
    case info = 0
    case warning = 1
    case breaking = 2

    static func < (lhs: DriftSeverity, rhs: DriftSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .info: return "Info"
        case .warning: return "Warning"
        case .breaking: return "Breaking"
        }
    }
}

struct DriftFinding: Identifiable, Equatable {
    let severity: DriftSeverity
    let title: String
    let detail: String
    let recommendation: String

    var id: String { "\(severity.rawValue):\(title)" }
}
