import Foundation

struct RedactionResult: Equatable {
    let text: String
    /// Category -> number of replacements, e.g. ["email": 2, "ipv4": 1].
    let counts: [String: Int]
    var total: Int { counts.values.reduce(0, +) }
}

/// Removes personal and device identifiers from any text before it can be
/// sent to a language model. This is a best-effort filter over well-known
/// shapes (emails, home paths, IPs, MACs, UUIDs, serials, tokens); it cannot
/// recognise a person's name in free text, so callers must also limit what
/// they collect in the first place and show the admin the redacted text.
enum PromptRedactor {

    private struct Rule {
        let category: String
        let regex: NSRegularExpression
        let template: String
    }

    private static let octet = "(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)"

    private static let rules: [Rule] = {
        func make(_ category: String, _ pattern: String, _ template: String, _ options: NSRegularExpression.Options = []) -> Rule {
            // Patterns are literals in this file; a failure is a programming error.
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                preconditionFailure("Invalid redaction pattern for \(category)")
            }
            return Rule(category: category, regex: regex, template: template)
        }
        return [
            make("token", "(bearer\\s+)[A-Za-z0-9._~+/=\\-]{16,}", "$1[TOKEN]", [.caseInsensitive]),
            make("api-key", "\\bsk-[A-Za-z0-9_\\-]{16,}", "[API_KEY]"),
            make("email", "[A-Z0-9._%+\\-]+@[A-Z0-9.\\-]+\\.[A-Z]{2,}", "[EMAIL]", [.caseInsensitive]),
            make("home-path", "/Users/[^/\\s\"'<>:]+", "/Users/[USER]"),
            make("uuid", "\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\b", "[UUID]"),
            make("mac-address", "\\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\\b", "[MAC]"),
            make("ipv4", "\\b(?:\(octet)\\.){3}\(octet)\\b", "[IP]"),
            make("serial", "(serial(?:\\s*number)?\\s*[:=]\\s*)[A-Z0-9]{8,14}", "$1[SERIAL]", [.caseInsensitive]),
            make("hostname", "\\b[A-Za-z0-9\\-]+\\.local\\b", "[HOST]")
        ]
    }()

    static func redact(_ input: String) -> RedactionResult {
        var text = input
        var counts: [String: Int] = [:]
        for rule in rules {
            let range = NSRange(text.startIndex..., in: text)
            let matches = rule.regex.numberOfMatches(in: text, options: [], range: range)
            guard matches > 0 else { continue }
            counts[rule.category, default: 0] += matches
            text = rule.regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: rule.template)
        }
        return RedactionResult(text: text, counts: counts)
    }

    /// A log excerpt is capped as well as redacted so a huge paste cannot
    /// ship megabytes of device data to a third party.
    static func redactAndTruncate(_ input: String, maxCharacters: Int) -> RedactionResult {
        let clipped = input.count > maxCharacters ? String(input.suffix(maxCharacters)) : input
        return redact(clipped)
    }
}
