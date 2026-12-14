import Foundation
import CryptoKit

/// Gates restricted sections behind an access code. Only a salted, iterated
/// SHA-256 digest of the code ships in the app, never the code itself, so it
/// can't be read out of the binary with `strings` or a plist.
enum AccessGate {
    private static let salt = "175ccca390cc587b485c8b8115c64a81"
    private static let rounds = 200_000
    private static let expected = "932ba4b0136416ff17c9b309e90a2125deab4a7a70440c76d01ed94baccb7936"

    static func digest(_ code: String) -> String {
        var data = Data((salt + code).utf8)
        for _ in 0..<rounds { data = Data(SHA256.hash(data: data)) }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    static func verify(_ code: String) -> Bool {
        let a = Array(digest(code).utf8), b = Array(expected.utf8)
        guard a.count == b.count else { return false }
        // Constant-time compare.
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// Unlocked for the current launch only; the code is asked again next time.
    @MainActor static var unlocked = false
}
