import XCTest
@testable import AppPackageBuilder

final class BootstrapperInstallerProfileTests: XCTestCase {
    func testVisualStudioGetsWorkloadArguments() throws {
        let args = try XCTUnwrap(BootstrapperInstallerProfile.arguments(forPackageId: "Microsoft.VisualStudio.Professional"))
        XCTAssertTrue(args.contains("--wait"))
        XCTAssertTrue(args.contains("--add Microsoft.VisualStudio.Workload.ManagedDesktop"))
    }
    func testOtherPackagesUnaffected() {
        XCTAssertNil(BootstrapperInstallerProfile.arguments(forPackageId: "7zip.7zip"))
        XCTAssertNil(BootstrapperInstallerProfile.arguments(forPackageId: "Microsoft.VisualStudioCode"))
    }
}
