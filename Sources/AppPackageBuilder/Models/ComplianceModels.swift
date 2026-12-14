import Foundation

enum RiskLevel: Int, Comparable, Codable {
    case low = 0
    case medium = 1
    case high = 2
    case critical = 3

    static func < (lhs: RiskLevel, rhs: RiskLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var label: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .critical: return "Critical"
        }
    }

    /// Points a silent grant at this level adds to the risk score.
    var weight: Int {
        switch self {
        case .low: return 1
        case .medium: return 2
        case .high: return 5
        case .critical: return 10
        }
    }
}

extension PPPCService {
    var riskLevel: RiskLevel {
        switch self {
        case .fullDiskAccess, .accessibility, .administratorFiles, .inputMonitoring, .screenRecording:
            return .critical
        case .camera, .microphone, .contacts, .photos, .calendar, .appleEvents:
            return .high
        case .desktopFolder, .documentsFolder, .downloadsFolder, .networkVolumes, .removableVolumes, .bluetooth:
            return .medium
        }
    }

    var riskRationale: String {
        switch self {
        case .fullDiskAccess: return "Unrestricted read access to protected user data such as Mail, Messages and backups."
        case .accessibility: return "Can observe and control other applications, including reading on-screen content."
        case .administratorFiles: return "Access to files owned by other users."
        case .inputMonitoring: return "Can record keystrokes and pointer input system-wide."
        case .screenRecording: return "Can capture everything displayed on screen, including other apps."
        case .camera: return "Access to the camera feed."
        case .microphone: return "Access to audio from the microphone."
        case .contacts: return "Access to the user's contacts."
        case .photos: return "Access to the user's photo library."
        case .calendar: return "Access to calendar events."
        case .appleEvents: return "Can script and control another named application."
        case .desktopFolder, .documentsFolder, .downloadsFolder: return "Access to files in a protected user folder."
        case .networkVolumes, .removableVolumes: return "Access to files on external or network storage."
        case .bluetooth: return "Access to paired Bluetooth devices."
        }
    }
}

struct ControlReference: Codable, Equatable, Hashable {
    let framework: String
    let id: String
    let title: String
}

/// Control references used to explain why a permission matters to an
/// auditor. They are for orientation: confirm the IDs against the framework
/// versions your auditors use. This is not legal or compliance advice.
enum ControlCatalog {
    static let nistLeastPrivilege = ControlReference(framework: "NIST SP 800-53 Rev. 5", id: "AC-6", title: "Least Privilege")
    static let nistLeastFunctionality = ControlReference(framework: "NIST SP 800-53 Rev. 5", id: "CM-7", title: "Least Functionality")
    static let nistUserInstalledSoftware = ControlReference(framework: "NIST SP 800-53 Rev. 5", id: "CM-11", title: "User-Installed Software")
    static let nistBoundaryProtection = ControlReference(framework: "NIST SP 800-53 Rev. 5", id: "SC-7", title: "Boundary Protection")
    static let nistSystemMonitoring = ControlReference(framework: "NIST SP 800-53 Rev. 5", id: "SI-4", title: "System Monitoring")
    static let soc2LogicalAccess = ControlReference(framework: "SOC 2 (2017 Trust Services Criteria)", id: "CC6.1", title: "Logical access security")
    static let soc2LeastPrivilege = ControlReference(framework: "SOC 2 (2017 Trust Services Criteria)", id: "CC6.3", title: "Role-based access and least privilege")
    static let soc2MaliciousSoftware = ControlReference(framework: "SOC 2 (2017 Trust Services Criteria)", id: "CC6.8", title: "Controls against unauthorized or malicious software")
    static let glbaAccessControls = ControlReference(framework: "GLBA Safeguards Rule", id: "16 CFR 314.4(c)(1)", title: "Access controls")
    static let naicAccessControls = ControlReference(framework: "NAIC Insurance Data Security Model Law (#668)", id: "Section 4(D)(2)(a)", title: "Access controls on information systems")
    static let cisPrivacy = ControlReference(framework: "CIS Apple macOS Benchmark", id: "Privacy & Security section", title: "Restrict application access to protected data")

    static let disclaimer = "Control references are for orientation only. Confirm the IDs against the framework versions your auditors use. This is not legal or compliance advice."
}

struct ComplianceItem: Identifiable, Equatable {
    /// Stable key, used to store the admin's justification.
    let key: String
    let category: String
    let subject: String
    let decision: String
    let risk: RiskLevel
    let riskPoints: Int
    /// True when the profile grants this without any user prompt.
    let silentGrant: Bool
    let evidence: [String]
    let rationale: String
    let controls: [ControlReference]
    var justification: String

    var id: String { key }

    var needsJustification: Bool {
        silentGrant && risk >= .high && justification.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct ComplianceReport: Equatable {
    let generatedAt: Date
    let appName: String
    let bundleIdentifier: String?
    let teamIdentifier: String?
    let isSigned: Bool
    let isNotarized: Bool
    let items: [ComplianceItem]

    var score: Int { items.reduce(0) { $0 + $1.riskPoints } }

    var rating: RiskLevel {
        switch score {
        case ..<5: return .low
        case ..<15: return .medium
        case ..<30: return .high
        default: return .critical
        }
    }

    var unjustifiedCount: Int { items.filter(\.needsJustification).count }
}
