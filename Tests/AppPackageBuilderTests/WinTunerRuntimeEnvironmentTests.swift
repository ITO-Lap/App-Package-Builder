import XCTest
@testable import AppPackageBuilder

final class WinTunerRuntimeEnvironmentTests: XCTestCase {
    func testNoRuntimeInheritsEnvironmentUnchanged() {
        XCTAssertNil(WinTunerCommandRunner.environment(runtimeDirectory: nil))
    }

    func testRuntimeDirectoryIsExported() {
        let dir = URL(fileURLWithPath: "/tmp/runtime")
        let env = WinTunerCommandRunner.environment(runtimeDirectory: dir)
        XCTAssertEqual(env?["BPB_RUNTIME_DIR"], "/tmp/runtime")
    }

    func testPlainTextKeepsRuntimeAndDisablesColor() {
        let env = WinTunerCommandRunner.environment(runtimeDirectory: URL(fileURLWithPath: "/r"), plainText: true)
        XCTAssertEqual(env?["NO_COLOR"], "1")
        XCTAssertEqual(env?["BPB_RUNTIME_DIR"], "/r")
    }
}
