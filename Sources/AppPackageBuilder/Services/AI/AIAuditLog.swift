import Foundation
import CryptoKit

struct AIAuditEvent: Codable, Equatable {
    enum Kind: String, Codable {
        case request, suggestion, accepted, rejected, error
    }

    let timestamp: Date
    let kind: Kind
    /// e.g. "pppc-recommendation", "pppc-admin-request", "troubleshooting".
    let feature: String
    let appBundleIdentifier: String?
    let model: String?
    /// Short, non-sensitive description such as "camera -> Deny (0.80)".
    let detail: String
    /// SHA-256 of the redacted prompt, so a request can be matched to its
    /// source without storing the prompt text itself.
    let promptSHA256: String?
    let redactionCount: Int?
}

protocol AIAuditLogging {
    func record(_ event: AIAuditEvent)
    func recentEvents(limit: Int) -> [AIAuditEvent]
}

enum AIHash {
    static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Append-only JSON Lines log of every AI request and every human decision
/// on its output, kept next to the drift baselines in Application Support.
final class AIAuditLog: AIAuditLogging {
    private let fileURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.fileURL = base
                .appendingPathComponent("AppPackageBuilder", isDirectory: true)
                .appendingPathComponent("ai-audit.jsonl")
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    func record(_ event: AIAuditEvent) {
        lock.lock()
        defer { lock.unlock() }
        guard var line = try? Self.encoder().encode(event) else { return }
        line.append(0x0A)
        do {
            try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: fileURL.path) {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: line)
            } else {
                try line.write(to: fileURL, options: .atomic)
            }
        } catch {
            // Auditing must never break the workflow it observes.
        }
    }

    func recentEvents(limit: Int) -> [AIAuditEvent] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL), let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let events = text.split(separator: "\n").compactMap { line -> AIAuditEvent? in
            try? decoder.decode(AIAuditEvent.self, from: Data(line.utf8))
        }
        return Array(events.suffix(limit).reversed())
    }
}
