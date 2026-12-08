import Foundation

/// A WinTuner-managed Win32 app found in the Intune tenant.
struct IntuneApp: Codable, Identifiable, Equatable {
    let graphId: String
    let packageId: String
    let name: String
    let currentVersion: String
    let latestVersion: String
    let updateAvailable: Bool
    let assigned: Bool
    let architecture: String
    let context: String

    var id: String { graphId }

    /// Maps the Intune-reported architecture to a packaging architecture.
    var packagingArchitecture: WinGetArchitecture {
        WinGetArchitecture(rawValue: architecture.lowercased()) ?? .x64
    }
}

enum IntuneConnectMode: String, CaseIterable, Identifiable {
    case interactive
    case secret
    var id: String { rawValue }
    var title: String {
        switch self {
        case .interactive: return "Sign in (interactive)"
        case .secret: return "App registration (client secret)"
        }
    }
}

/// One line of output from the worker process.
enum IntuneWorkerMessage: Equatable {
    case log(id: String, message: String)
    case result(id: String, ok: Bool, data: Data?, error: String?)
    /// Anything that isn't valid protocol JSON (module warnings, stderr...).
    case raw(String)

    static func parse(_ line: String) -> IntuneWorkerMessage {
        guard let bytes = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              let type = obj["type"] as? String else {
            return .raw(line)
        }
        let id = obj["id"] as? String ?? ""
        switch type {
        case "log":
            return .log(id: id, message: obj["message"] as? String ?? "")
        case "result":
            var data: Data?
            if let payload = obj["data"], JSONSerialization.isValidJSONObject(payload) {
                data = try? JSONSerialization.data(withJSONObject: payload)
            }
            return .result(id: id, ok: obj["ok"] as? Bool ?? false, data: data, error: obj["error"] as? String)
        default:
            return .raw(line)
        }
    }
}
