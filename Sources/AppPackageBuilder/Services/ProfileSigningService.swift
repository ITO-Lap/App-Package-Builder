import Foundation

struct ProfileSigningIdentity: Equatable, Identifiable {
    let name: String
    let sha1: String
    var id: String { sha1 }
}

enum ProfileSigningError: LocalizedError {
    case outputExists(String)
    case failed(String)
    case verificationFailed

    var errorDescription: String? {
        switch self {
        case .outputExists(let name):
            return "\(name) already exists next to the profile. Move or rename it first."
        case .failed(let message):
            return "Signing failed: \(message)"
        case .verificationFailed:
            return "The signed file did not verify against the original, so it was removed."
        }
    }
}

/// Signs an existing `.mobileconfig` as a CMS message with `security cms`,
/// using a certificate and private key already in the user's keychain. It
/// never exports or stores key material.
struct ProfileSigningService {
    private let runner: ProcessRunning
    private let fileManager: FileManager

    init(runner: ProcessRunning = ProcessRunner(), fileManager: FileManager = .default) {
        self.runner = runner
        self.fileManager = fileManager
    }

    static func parseIdentities(_ text: String) -> [ProfileSigningIdentity] {
        guard let expression = try? NSRegularExpression(pattern: "^\\s*\\d+\\)\\s+([0-9A-Fa-f]{40})\\s+\"(.+)\"\\s*$") else { return [] }
        var seen = Set<String>()
        var result: [ProfileSigningIdentity] = []
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = expression.firstMatch(in: line, options: [], range: range), match.numberOfRanges == 3,
                  let hashRange = Range(match.range(at: 1), in: line),
                  let nameRange = Range(match.range(at: 2), in: line) else { continue }
            let hash = String(line[hashRange]).uppercased()
            guard seen.insert(hash).inserted else { continue }
            result.append(ProfileSigningIdentity(name: String(line[nameRange]), sha1: hash))
        }
        return result
    }

    func identities() async -> [ProfileSigningIdentity] {
        guard let output = try? await runner.run("/usr/bin/security", arguments: ["find-identity", "-v"], currentDirectory: nil, environment: nil, onOutputLine: nil),
              output.exitCode == 0 else { return [] }
        return Self.parseIdentities(output.stdout)
    }

    static func signedURL(for profile: URL) -> URL {
        let base = profile.deletingPathExtension().lastPathComponent
        return profile.deletingLastPathComponent().appendingPathComponent("\(base)-signed.mobileconfig")
    }

    @discardableResult
    func sign(profile: URL, identity: ProfileSigningIdentity) async throws -> URL {
        let output = Self.signedURL(for: profile)
        guard !fileManager.fileExists(atPath: output.path) else {
            throw ProfileSigningError.outputExists(output.lastPathComponent)
        }
        let original = try Data(contentsOf: profile)

        let signed = try await runner.run(
            "/usr/bin/security",
            arguments: ["cms", "-S", "-N", identity.name, "-i", profile.path, "-o", output.path],
            currentDirectory: nil, environment: nil, onOutputLine: nil
        )
        guard signed.exitCode == 0 else {
            let message = signed.stderr.split(whereSeparator: \.isNewline).first.map(String.init) ?? "exit code \(signed.exitCode)"
            throw ProfileSigningError.failed(message)
        }

        // Decode what was just written and compare it with the original, so
        // a corrupt or empty signature is never handed over as "signed".
        let decoded = try await runner.run(
            "/usr/bin/security", arguments: ["cms", "-D", "-i", output.path],
            currentDirectory: nil, environment: nil, onOutputLine: nil
        )
        let decodedObject = try? PropertyListSerialization.propertyList(from: Data(decoded.stdout.utf8), options: [], format: nil) as? NSDictionary
        let originalObject = try? PropertyListSerialization.propertyList(from: original, options: [], format: nil) as? NSDictionary
        guard decoded.exitCode == 0, let decodedObject, let originalObject, decodedObject.isEqual(originalObject) else {
            try? fileManager.removeItem(at: output)
            throw ProfileSigningError.verificationFailed
        }
        return output
    }
}
