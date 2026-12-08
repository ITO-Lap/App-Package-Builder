import Foundation

/// The subset of a `winget install` / `winget download` command line that
/// this app can honor when packaging locally.
struct ParsedWinGetCommand: Equatable {
    var packageId: String
    var version: String?
    var architecture: WinGetArchitecture?
    var scope: WinGetInstallScope?
    var locale: String?
    var installerType: WinGetInstallerType?
    /// From `--override` (replaces the installer's silent switches).
    var installerArguments: String?
    /// Flags that were understood but have no effect on packaging
    /// (e.g. `--accept-package-agreements`), for display in the terminal.
    var ignoredFlags: [String] = []
}

enum WinGetCommandParserError: LocalizedError, Equatable {
    case empty
    case unsupportedVerb(String)
    case unterminatedQuote
    case missingId
    case invalidId(String)
    case missingValue(String)
    case invalidValue(flag: String, value: String)

    var errorDescription: String? {
        switch self {
        case .empty:
            return "Enter a winget command, e.g. winget install -e --id Microsoft.VisualStudio.Professional"
        case .unsupportedVerb(let verb):
            return "Only \"winget install\", \"winget upgrade\" and \"winget download\" commands are supported (got \"\(verb)\")."
        case .unterminatedQuote:
            return "The command has an unterminated quote."
        case .missingId:
            return "No package ID found. Use --id <Publisher.Package>."
        case .invalidId(let id):
            return "\"\(id)\" is not a valid WinGet package ID (expected Publisher.Package)."
        case .missingValue(let flag):
            return "\(flag) requires a value."
        case .invalidValue(let flag, let value):
            return "\"\(value)\" is not a supported value for \(flag)."
        }
    }
}

/// Parses a pasted winget command into structured fields. Pure and
/// shell-free: the text is tokenized (honoring single/double quotes) and
/// never executed or interpolated anywhere.
enum WinGetCommandParser {

    /// Flags that take a value we do not use for packaging.
    private static let ignoredValueFlags: Set<String> = [
        "--source", "-s", "--name", "--moniker", "--tag", "--command", "--log", "-o",
        "--custom", "--location", "-l", "--header", "--authentication-mode",
        "--authentication-account", "--download-directory", "-d", "--rename", "--manifest", "-m"
    ]

    static func parse(_ input: String) throws -> ParsedWinGetCommand {
        var tokens = try tokenize(input)
        guard !tokens.isEmpty else { throw WinGetCommandParserError.empty }

        if tokens.first?.lowercased() == "winget" || tokens.first?.lowercased() == "winget.exe" {
            tokens.removeFirst()
        }
        guard let verb = tokens.first else { throw WinGetCommandParserError.empty }
        switch verb.lowercased() {
        case "install", "add", "download", "upgrade", "update":
            tokens.removeFirst()
        default:
            throw WinGetCommandParserError.unsupportedVerb(verb)
        }

        var id: String?
        var positional: String?
        var result = ParsedWinGetCommand(packageId: "")
        var index = 0

        // `--override` takes installer switches, which legitimately start with
        // `-` (e.g. --override "--quiet --wait"), so its value may begin with a dash.
        func value(for flag: String) throws -> String {
            index += 1
            let allowDash = flag.lowercased() == "--override"
            guard index < tokens.count, allowDash || !tokens[index].hasPrefix("-") || tokens[index] == "-" else {
                throw WinGetCommandParserError.missingValue(flag)
            }
            return tokens[index]
        }

        while index < tokens.count {
            let token = tokens[index]
            // Support --flag=value.
            var flag = token
            var inlineValue: String?
            if token.hasPrefix("--"), let eq = token.firstIndex(of: "=") {
                flag = String(token[..<eq])
                inlineValue = String(token[token.index(after: eq)...])
            }
            func next() throws -> String { try inlineValue ?? value(for: flag) }

            switch flag.lowercased() {
            case "--id":
                id = try next()
            case "-v", "--version":
                result.version = try next()
            case "-a", "--architecture":
                let raw = try next()
                guard let arch = WinGetArchitecture(rawValue: raw.lowercased()) else {
                    throw WinGetCommandParserError.invalidValue(flag: flag, value: raw)
                }
                result.architecture = arch
            case "--scope":
                let raw = try next()
                switch raw.lowercased() {
                case "machine": result.scope = .machine
                case "user": result.scope = .user
                default: throw WinGetCommandParserError.invalidValue(flag: flag, value: raw)
                }
            case "--locale":
                result.locale = try next()
            case "--installer-type":
                let raw = try next()
                guard let type = WinGetInstallerType(manifestValue: raw) else {
                    throw WinGetCommandParserError.invalidValue(flag: flag, value: raw)
                }
                result.installerType = type
            case "--override":
                result.installerArguments = try next()
            case "-e", "--exact":
                break
            case let f where ignoredValueFlags.contains(f):
                _ = try next()
                result.ignoredFlags.append(flag)
            case let f where f.hasPrefix("-"):
                result.ignoredFlags.append(flag)
            default:
                // First bare token is the query (`winget install Foo.Bar`).
                if positional == nil { positional = token }
            }
            index += 1
        }

        let candidate = id ?? positional
        guard let candidate, !candidate.isEmpty else { throw WinGetCommandParserError.missingId }
        guard WinGetManifestPath.isValidId(candidate) else {
            throw WinGetCommandParserError.invalidId(candidate)
        }
        result.packageId = candidate
        return result
    }

    /// Splits on whitespace, honoring single and double quotes. `\` is not an
    /// escape character (Windows paths and switches use it literally).
    static func tokenize(_ input: String) throws -> [String] {
        var tokens: [String] = []
        var current = ""
        var inToken = false
        var quote: Character?

        for char in input {
            if let q = quote {
                if char == q { quote = nil } else { current.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
                inToken = true
            } else if char.isWhitespace {
                if inToken { tokens.append(current); current = ""; inToken = false }
            } else {
                current.append(char)
                inToken = true
            }
        }
        if quote != nil { throw WinGetCommandParserError.unterminatedQuote }
        if inToken { tokens.append(current) }
        return tokens
    }
}
