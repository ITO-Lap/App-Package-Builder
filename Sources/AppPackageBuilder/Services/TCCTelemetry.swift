import Foundation
import CryptoKit

// MARK: - Events

struct TCCEvent: Equatable {
    enum Kind: Equatable {
        case prompting
        case allowed
        case denied
    }

    let client: String
    let service: PPPCService?
    /// The service as written in the log (e.g. "Camera"), kept so services this
    /// app does not model are still counted rather than silently dropped.
    let rawService: String
    let kind: Kind
}

/// Best-effort parser for `tccd` entries exported with `log show`. The line
/// layout differs between macOS versions, so it looks for the stable
/// `service=kTCCService<Name>` and client fields instead of a fixed format,
/// and ignores any line it cannot read.
enum TCCLogParser {

    private static func regex(_ pattern: String) -> NSRegularExpression {
        guard let expression = try? NSRegularExpression(pattern: pattern) else {
            preconditionFailure("Invalid TCC pattern")
        }
        return expression
    }

    private static let serviceRegex = regex("service[=:]\\s*\"?kTCCService([A-Za-z]+)")
    private static let clientRegexes: [NSRegularExpression] = [
        regex("identifier[=:]\\s*\"?([A-Za-z0-9._\\-]+)"),
        regex("Sub:\\{([A-Za-z0-9._\\-]+)\\}"),
        regex("client[=:]\\s*\"?([A-Za-z0-9._\\-/]+)")
    ]
    private static let authValueRegex = regex("authValue[=:]\\s*(\\d+)")

    private static func firstGroup(_ expression: NSRegularExpression, in line: String) -> String? {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = expression.firstMatch(in: line, options: [], range: range), match.numberOfRanges > 1,
              let groupRange = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[groupRange])
    }

    static func parse(_ text: String) -> [TCCEvent] {
        var events: [TCCEvent] = []
        for substring in text.split(whereSeparator: \.isNewline) {
            let line = String(substring)
            let isPrompting = line.contains("AUTHREQ_PROMPTING")
            let isResult = line.contains("AUTHREQ_RESULT")
            guard isPrompting || isResult else { continue }
            guard let rawService = firstGroup(serviceRegex, in: line) else { continue }
            var client: String?
            for expression in clientRegexes {
                if let found = firstGroup(expression, in: line) { client = found; break }
            }
            guard let client else { continue }

            let kind: TCCEvent.Kind
            if isPrompting {
                kind = .prompting
            } else if let value = firstGroup(authValueRegex, in: line).flatMap(Int.init) {
                // 0 = denied, 2 = allowed, 3 = limited. Other values are not counted.
                switch value {
                case 0: kind = .denied
                case 2, 3: kind = .allowed
                default: continue
                }
            } else {
                continue
            }

            let service = PPPCService.allCases.first { $0.tccServiceKey == rawService }
            events.append(TCCEvent(client: client, service: service, rawService: rawService, kind: kind))
        }
        return events
    }
}

// MARK: - Aggregation

struct TCCServiceStat: Identifiable, Equatable {
    let client: String
    let service: PPPCService?
    let rawService: String
    var prompts: Int
    var allowed: Int
    var denied: Int
    var deviceIDs: Set<String>

    var id: String { "\(client)|\(rawService)" }
    var serviceName: String { service?.displayName ?? rawService }
}

struct TCCTelemetry: Equatable {
    var devicesImported: Int
    var stats: [TCCServiceStat]
}

struct TelemetryFinding: Identifiable, Equatable {
    let severity: ProfileLintSeverity
    let title: String
    let detail: String
    var id: String { "\(severity.rawValue)|\(title)" }
}

enum TCCTelemetryAnalyzer {

    /// A stable, non-reversible label for a device log file, so reports can
    /// say "3 devices" without carrying hostnames or serial numbers.
    static func pseudonym(forDeviceLabel label: String) -> String {
        let digest = SHA256.hash(data: Data(label.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    static func aggregate(_ devices: [(deviceID: String, events: [TCCEvent])]) -> TCCTelemetry {
        var byKey: [String: TCCServiceStat] = [:]
        for device in devices {
            for event in device.events {
                let key = "\(event.client)|\(event.rawService)"
                var stat = byKey[key] ?? TCCServiceStat(client: event.client, service: event.service, rawService: event.rawService, prompts: 0, allowed: 0, denied: 0, deviceIDs: [])
                switch event.kind {
                case .prompting: stat.prompts += 1
                case .allowed: stat.allowed += 1
                case .denied: stat.denied += 1
                }
                stat.deviceIDs.insert(device.deviceID)
                byKey[key] = stat
            }
        }
        let stats = byKey.values.sorted { lhs, rhs in
            lhs.deviceIDs.count != rhs.deviceIDs.count ? lhs.deviceIDs.count > rhs.deviceIDs.count : lhs.id < rhs.id
        }
        return TCCTelemetry(devicesImported: devices.count, stats: stats)
    }

    /// Compares what devices report with the profile being built, for one app.
    static func findings(
        for bundleIdentifier: String,
        entries: [PPPCEntry],
        telemetry: TCCTelemetry
    ) -> [TelemetryFinding] {
        var out: [TelemetryFinding] = []
        let total = max(telemetry.devicesImported, 1)
        let relevant = telemetry.stats.filter { $0.client == bundleIdentifier && $0.prompts > 0 }

        for stat in relevant {
            let devices = stat.deviceIDs.count
            let share = Double(devices) / Double(total)
            let severity: ProfileLintSeverity = share >= 0.25 ? .warning : .info
            let prefix = "\(stat.serviceName): prompted on \(devices) of \(telemetry.devicesImported) device(s)"

            guard let service = stat.service else {
                out.append(TelemetryFinding(severity: .info, title: prefix, detail: "This permission is not one this tool can configure, so no change is suggested."))
                continue
            }
            let decision = entries.first { $0.service == service }?.decision

            switch decision {
            case nil:
                if service.capability == .allowOrDeny {
                    out.append(TelemetryFinding(severity: severity, title: prefix, detail: "Your profile has no rule for it. If this access is expected, add an Allow rule; otherwise leave the prompt in place."))
                } else {
                    out.append(TelemetryFinding(severity: .info, title: prefix, detail: "A profile cannot allow \(service.displayName) silently. The prompt is expected; choose Deny or, where offered, let standard users approve it."))
                }
            case .allow?:
                out.append(TelemetryFinding(severity: .warning, title: prefix, detail: "Your profile allows it, yet users were still prompted. Check that the code requirement matches the installed app, that the profile is installed in the system scope, and that the Team ID has not changed."))
            case .allowStandardUserToApprove?:
                out.append(TelemetryFinding(severity: .info, title: prefix, detail: "Prompting is expected: this rule lets standard users approve the prompt rather than granting access."))
            case .deny?:
                if stat.allowed > 0 {
                    out.append(TelemetryFinding(severity: .warning, title: prefix, detail: "Your profile denies it, yet some devices recorded access as allowed. Check those devices for a conflicting or older profile."))
                }
            }
        }
        return out.sorted { $0.severity != $1.severity ? $0.severity > $1.severity : $0.title < $1.title }
    }
}
