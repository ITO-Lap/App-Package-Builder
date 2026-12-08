import Foundation

/// A detection rule tree, rendered by a later `WindowsDetectionGeneratorService`
/// into Endpoint Central / Intune compatible detection script text. Modeled as
/// an `indirect enum` so `combined` can nest arbitrarily deep AND/OR trees
/// without a separate reference type.
indirect enum DetectionRule: Codable, Equatable {
    case msiProductCode(String)
    /// For HKLM\SOFTWARE paths this checks both the 64-bit and 32-bit
    /// (WOW6432Node) registry views; use `registryValueInView` to restrict.
    case registryValue(path: String, valueName: String, expected: String)
    case registryValueInView(path: String, valueName: String, expected: String, view: RegistryView)
    /// Matches an Uninstall-key entry by DisplayName (`-like` wildcards) and
    /// compares its DisplayVersion. Survives MSI major upgrades, where the
    /// product code changes every release.
    case uninstallDisplayVersion(displayName: String, comparator: Comparator, version: String)
    /// HKCU value checked for every loaded user hive (detection runs as SYSTEM).
    /// An empty `expected` means "the value exists".
    case perUserRegistryValue(subKey: String, valueName: String, expected: String)
    /// File under `%LocalAppData%` (relative path) in any user profile.
    case perUserFileExists(relativePath: String)
    case fileExists(path: String)
    case fileVersion(path: String, comparator: Comparator, version: String)
    case powerShellCustom(script: String)
    case combined(operator: LogicalOperator, rules: [DetectionRule])

    /// Comparison used when checking a file's version against `version`.
    enum Comparator: String, Codable, CaseIterable, Identifiable {
        case equals
        case greaterThanOrEqual
        case greaterThan
        case lessThanOrEqual
        case lessThan

        var id: String { rawValue }
    }

    /// Which registry view a HKLM\SOFTWARE check reads on a 64-bit client.
    enum RegistryView: String, Codable, CaseIterable, Identifiable {
        case both
        case x64
        case x86

        var id: String { rawValue }
    }

    /// MSI detection that keeps working after a major upgrade changes the
    /// product code: product code OR an Uninstall DisplayVersion >= `version`.
    static func msiWithDisplayVersionFallback(productCode: String, displayName: String, version: String) -> DetectionRule {
        .combined(operator: .or, rules: [
            .msiProductCode(productCode),
            .uninstallDisplayVersion(displayName: displayName, comparator: .greaterThanOrEqual, version: version)
        ])
    }

    /// How child rules combine inside a `combined` node.
    enum LogicalOperator: String, Codable, CaseIterable, Identifiable {
        case and
        case or

        var id: String { rawValue }
    }
}
