import XCTest
@testable import AppPackageBuilder

final class WinGetCommandParserTests: XCTestCase {

    func testBasicInstallCommand() throws {
        let p = try WinGetCommandParser.parse("winget install -e --id Microsoft.VisualStudio.Professional")
        XCTAssertEqual(p.packageId, "Microsoft.VisualStudio.Professional")
        XCTAssertNil(p.version)
    }

    func testFlagsAndQuotedOverride() throws {
        let p = try WinGetCommandParser.parse(
            #"winget install --id=7zip.7zip -v 24.09 -a arm64 --scope user --locale en-US --override "/S /D=C:\Tools" --accept-package-agreements"#
        )
        XCTAssertEqual(p.packageId, "7zip.7zip")
        XCTAssertEqual(p.version, "24.09")
        XCTAssertEqual(p.architecture, .arm64)
        XCTAssertEqual(p.scope, .user)
        XCTAssertEqual(p.locale, "en-US")
        XCTAssertEqual(p.installerArguments, #"/S /D=C:\Tools"#)
        XCTAssertEqual(p.ignoredFlags, ["--accept-package-agreements"])
    }

    func testPositionalIdAndSourceIgnored() throws {
        let p = try WinGetCommandParser.parse("install Git.Git -s winget")
        XCTAssertEqual(p.packageId, "Git.Git")
        XCTAssertEqual(p.ignoredFlags, ["-s"])
    }

    func testErrors() {
        XCTAssertThrowsError(try WinGetCommandParser.parse("  ")) { XCTAssertEqual($0 as? WinGetCommandParserError, .empty) }
        XCTAssertThrowsError(try WinGetCommandParser.parse("winget uninstall --id A.B"))
        XCTAssertThrowsError(try WinGetCommandParser.parse("winget install -e")) { XCTAssertEqual($0 as? WinGetCommandParserError, .missingId) }
        XCTAssertThrowsError(try WinGetCommandParser.parse("winget install --id Foo; rm -rf /"))
        XCTAssertThrowsError(try WinGetCommandParser.parse("winget install --id A.B --override \"x")) { XCTAssertEqual($0 as? WinGetCommandParserError, .unterminatedQuote) }
        XCTAssertThrowsError(try WinGetCommandParser.parse("winget install --id A.B -a mips"))
    }

    func testOverrideValueMayStartWithADash() throws {
        let parsed = try WinGetCommandParser.parse(#"winget install --id A.B --override "--quiet --wait --norestart""#)
        XCTAssertEqual(parsed.installerArguments, "--quiet --wait --norestart")
    }
}
