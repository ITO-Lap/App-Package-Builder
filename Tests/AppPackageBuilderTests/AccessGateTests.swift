import XCTest
@testable import AppPackageBuilder

final class AccessGateTests: XCTestCase {
    func testVerify() {
        XCTAssertTrue(AccessGate.verify(String(["AK", "VERMA", "87"].joined())))
        XCTAssertFalse(AccessGate.verify("akverma87"))
        XCTAssertFalse(AccessGate.verify(""))
    }
}
