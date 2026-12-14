import Foundation

struct FleetAppEntry: Identifiable, Equatable {
    let signature: AppSignatureInfo
    let extensions: [DetectedSystemExtension]
    let backgroundItems: [DetectedBackgroundItem]

    var id: String { signature.appPath }

    /// A rough measure of how much sensitive surface an app has: the privacy
    /// services it declares, extensions, background items, plus a penalty for
    /// being unsigned. It reflects what the app asks for, not what is granted.
    var exposureScore: Int {
        var score = signature.declaredPrivacyServices.reduce(0) { $0 + $1.riskLevel.weight }
        score += extensions.count * RiskLevel.high.weight
        for item in backgroundItems {
            let runsAsRoot = item.kind == .launchDaemon || item.kind == .privilegedHelper
            score += runsAsRoot ? RiskLevel.high.weight : RiskLevel.medium.weight
        }
        if !signature.isSigned { score += RiskLevel.critical.weight }
        return score
    }
}

struct FleetServiceRow: Identifiable, Equatable {
    let service: PPPCService
    let apps: [String]
    var id: String { service.rawValue }
}

struct FleetScanFailure: Error, Identifiable, Equatable {
    let path: String
    let message: String
    var id: String { path }
}

struct FleetScanResult: Equatable {
    var directory: String
    var scannedAt: Date
    var entries: [FleetAppEntry]
    var failures: [FleetScanFailure]
}

struct FleetFinding: Identifiable, Equatable {
    let severity: ProfileLintSeverity
    let title: String
    let detail: String
    let apps: [String]

    var id: String { "\(severity.rawValue):\(title)" }
}
