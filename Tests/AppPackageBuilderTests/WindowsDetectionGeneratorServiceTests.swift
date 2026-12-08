import XCTest
@testable import AppPackageBuilder

/// Asserts on the generated PowerShell text. There is no Windows host in the
/// test environment, so the scripts themselves are not executed here.
final class WindowsDetectionGeneratorServiceTests: XCTestCase {
    private let generator = WindowsDetectionGeneratorService()

    private func script(_ rule: DetectionRule) -> String {
        generator.generateDetectionScript(rules: rule)
    }

    // MARK: Registry views

    func testHklmRegistryValueChecksBothViewsAndUsesDotNetViewHelper() {
        let text = script(.registryValue(path: "HKLM:\\SOFTWARE\\Vendor\\App", valueName: "Version", expected: "1.0"))
        XCTAssertTrue(text.contains("$subKey = \"SOFTWARE\\Vendor\\App\""))
        XCTAssertTrue(text.contains("foreach ($view in @('x64', 'x86'))"))
        XCTAssertTrue(text.contains("function Get-HklmValue"))
        XCTAssertTrue(text.contains("[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine"))
        XCTAssertFalse(text.contains("Test-Path $regPath"))
    }

    func testRegistryValueInViewRestrictsToOneView() {
        let x86 = script(.registryValueInView(path: "HKLM:\\SOFTWARE\\Vendor\\App", valueName: "V", expected: "1", view: .x86))
        XCTAssertTrue(x86.contains("foreach ($view in @('x86'))"))
        let x64 = script(.registryValueInView(path: "HKLM:\\SOFTWARE\\Vendor\\App", valueName: "V", expected: "1", view: .x64))
        XCTAssertTrue(x64.contains("foreach ($view in @('x64'))"))
    }

    func testExplicitWow6432NodePathIsMappedToThe32BitView() {
        let text = script(.registryValue(path: "HKLM:\\SOFTWARE\\WOW6432Node\\Vendor\\App", valueName: "V", expected: "1"))
        XCTAssertTrue(text.contains("$subKey = \"SOFTWARE\\Vendor\\App\""))
        XCTAssertTrue(text.contains("foreach ($view in @('x86'))"))
    }

    func testNonSoftwareHklmKeyReadsOnlyTheSharedView() {
        let text = script(.registryValue(path: "HKLM:\\SYSTEM\\CurrentControlSet\\Services\\Foo", valueName: "Start", expected: "2"))
        XCTAssertTrue(text.contains("foreach ($view in @('x64'))"))
    }

    func testNonHklmRegistryPathKeepsLegacyRendering() {
        let text = script(.registryValue(path: "HKCU:\\Software\\Foo", valueName: "V", expected: "1"))
        XCTAssertTrue(text.contains("Test-Path $regPath"))
        XCTAssertFalse(text.contains("function Get-HklmValue"))
    }

    // MARK: Uninstall DisplayVersion

    func testUninstallDisplayVersionRendersComparatorAndBothViews() {
        let text = script(.uninstallDisplayVersion(displayName: "Contoso App*", comparator: .greaterThanOrEqual, version: "2.1.0"))
        XCTAssertTrue(text.contains("$namePattern = \"Contoso App*\""))
        XCTAssertTrue(text.contains("ConvertTo-DetectVersion '2.1.0'"))
        XCTAssertTrue(text.contains("if ($actualVersion -ge $requiredVersion) { return $true }"))
        XCTAssertTrue(text.contains("foreach ($view in @('x64', 'x86'))"))
        XCTAssertTrue(text.contains("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall"))
        XCTAssertTrue(text.contains("function ConvertTo-DetectVersion"))
    }

    func testEveryComparatorMapsToItsPowerShellOperator() {
        let expected: [DetectionRule.Comparator: String] = [
            .equals: "-eq", .greaterThanOrEqual: "-ge", .greaterThan: "-gt", .lessThanOrEqual: "-le", .lessThan: "-lt"
        ]
        for (comparator, op) in expected {
            let text = script(.uninstallDisplayVersion(displayName: "A", comparator: comparator, version: "1.0"))
            XCTAssertTrue(text.contains("if ($actualVersion \(op) $requiredVersion)"), "\(comparator)")
        }
    }

    func testMsiFallbackCombinesProductCodeAndDisplayVersionWithOr() {
        let rule = DetectionRule.msiWithDisplayVersionFallback(productCode: "{ABC}", displayName: "Contoso", version: "3.0.0")
        guard case .combined(let op, let children) = rule else { return XCTFail("expected combined rule") }
        XCTAssertEqual(op, .or)
        XCTAssertEqual(children.count, 2)
        let text = script(rule)
        XCTAssertTrue(text.contains("{ABC}"))
        XCTAssertTrue(text.contains("return ($child0 -or $child1)"))
        XCTAssertTrue(text.contains("$namePattern = \"Contoso\""))
        // Helpers are defined once, before Test-Rule.
        XCTAssertEqual(text.components(separatedBy: "function Open-HklmView").count - 1, 1)
        XCTAssertLessThan(text.range(of: "function Open-HklmView")!.lowerBound, text.range(of: "function Test-Rule")!.lowerBound)
    }

    // MARK: Per-user

    func testPerUserRegistryValueReadsLoadedHivesOnly() {
        let text = script(.perUserRegistryValue(subKey: "Software\\Vendor\\App", valueName: "InstallDir", expected: ""))
        XCTAssertTrue(text.contains("$subKey = \"Software\\Vendor\\App\""))
        XCTAssertTrue(text.contains("[Microsoft.Win32.RegistryHive]::Users"))
        XCTAssertTrue(text.contains("foreach ($userProfile in Get-UserProfiles)"))
        XCTAssertTrue(text.contains("$expected -eq ''"))
        XCTAssertTrue(text.contains("^S-1-(5-21|12-1)-"))
        // Read-only: never mounts a hive.
        XCTAssertFalse(text.contains("reg load"))
        XCTAssertFalse(text.contains("reg.exe"))
        XCTAssertFalse(text.contains("RegLoadKey"))
    }

    func testPerUserFileExistsStripsLocalAppDataPrefixAndRejectsTraversal() {
        let text = script(.perUserFileExists(relativePath: "%LocalAppData%\\Programs\\App\\app.exe"))
        XCTAssertTrue(text.contains("$relativePath = \"Programs\\App\\app.exe\""))
        XCTAssertTrue(text.contains("Join-Path (Join-Path $userProfile.Path 'AppData\\Local') $relativePath"))
        XCTAssertTrue(text.contains("IsPathRooted($relativePath)"))
        XCTAssertTrue(text.contains("\\.\\."))
        XCTAssertFalse(text.contains("$profile "), "must not shadow the $PROFILE automatic variable")
    }

    // MARK: Escaping

    func testDollarExpansionIsEscapedInDoubleQuotedValues() {
        let text = script(.registryValue(path: "HKCU:\\Software\\$(calc)", valueName: "$env:USERNAME", expected: "a\"b`c"))
        XCTAssertTrue(text.contains("`$(calc)"))
        XCTAssertTrue(text.contains("`$env:USERNAME"))
        XCTAssertTrue(text.contains("a`\"b``c"))
        XCTAssertFalse(text.contains("\"HKCU:\\Software\\$(calc)\""))
    }

    func testSingleQuotedVersionCannotBreakOutOfItsString() {
        let text = script(.fileVersion(path: "C:\\a.exe", comparator: .equals, version: "1.0'; calc; '"))
        XCTAssertTrue(text.contains("[Version]'1.0''; calc; '''"))
        let uninstall = script(.uninstallDisplayVersion(displayName: "A", comparator: .equals, version: "1'; calc; '"))
        XCTAssertTrue(uninstall.contains("ConvertTo-DetectVersion '1''; calc; '''"))
    }

    func testPerUserValuesAreEscaped() {
        let text = script(.perUserRegistryValue(subKey: "S\\$(x)", valueName: "n\"", expected: "e`"))
        XCTAssertTrue(text.contains("`$(x)"))
        XCTAssertTrue(text.contains("n`\""))
        XCTAssertTrue(text.contains("e``"))
    }

    // MARK: Backward compatibility

    func testLegacySavedRulesStillDecode() throws {
        let json = #"{"combined":{"operator":"and","rules":[{"msiProductCode":{"_0":"{X}"}},{"registryValue":{"path":"HKLM:\\SOFTWARE\\A","valueName":"V","expected":"1"}}]}}"#
        let rule = try JSONDecoder().decode(DetectionRule.self, from: Data(json.utf8))
        XCTAssertEqual(rule, .combined(operator: .and, rules: [
            .msiProductCode("{X}"),
            .registryValue(path: "HKLM:\\SOFTWARE\\A", valueName: "V", expected: "1")
        ]))
    }

    func testNewRulesRoundTripThroughCodable() throws {
        let rule = DetectionRule.combined(operator: .or, rules: [
            .registryValueInView(path: "HKLM:\\SOFTWARE\\A", valueName: "V", expected: "1", view: .x86),
            .uninstallDisplayVersion(displayName: "A*", comparator: .greaterThan, version: "1.0"),
            .perUserRegistryValue(subKey: "Software\\A", valueName: "V", expected: ""),
            .perUserFileExists(relativePath: "A\\a.exe")
        ])
        let decoded = try JSONDecoder().decode(DetectionRule.self, from: JSONEncoder().encode(rule))
        XCTAssertEqual(decoded, rule)
    }
}
