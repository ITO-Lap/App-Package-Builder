import Foundation

protocol DriftBaselineStoring {
    func load(bundleIdentifier: String) -> ManagedSettingsSnapshot?
    func save(_ snapshot: ManagedSettingsSnapshot) throws
}

enum DriftBaselineStoreError: LocalizedError {
    case missingBundleIdentifier

    var errorDescription: String? {
        switch self {
        case .missingBundleIdentifier:
            return "This application has no bundle identifier, so a baseline cannot be saved for it."
        }
    }
}

/// Stores one JSON baseline per bundle identifier under Application Support,
/// next to the build history file.
final class DriftBaselineStore: DriftBaselineStoring {
    private let directory: URL
    private let fileManager: FileManager

    init(directory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directory {
            self.directory = directory
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directory = base
                .appendingPathComponent("AppPackageBuilder", isDirectory: true)
                .appendingPathComponent("DriftBaselines", isDirectory: true)
        }
    }

    func load(bundleIdentifier: String) -> ManagedSettingsSnapshot? {
        guard let data = try? Data(contentsOf: fileURL(for: bundleIdentifier)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ManagedSettingsSnapshot.self, from: data)
    }

    func save(_ snapshot: ManagedSettingsSnapshot) throws {
        guard let bundleIdentifier = snapshot.app.bundleIdentifier, !bundleIdentifier.isEmpty else {
            throw DriftBaselineStoreError.missingBundleIdentifier
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL(for: bundleIdentifier), options: .atomic)
    }

    /// Bundle IDs are reverse-DNS, but this still strips anything that could
    /// escape the baselines directory.
    private func fileURL(for bundleIdentifier: String) -> URL {
        let safe = String(bundleIdentifier.map { character -> Character in
            character.isLetter || character.isNumber || character == "." || character == "-" ? character : "_"
        })
        return directory.appendingPathComponent("\(safe).json")
    }
}
