import XCTest
@testable import AppPackageBuilder

final class OfflineKitGeneratorTests: XCTestCase {
    private let ws = BootstrapperInstallerProfile.defaultVisualStudioWorkloads

    func testKitContents() throws {
        let kit = try XCTUnwrap(OfflineKitGenerator.visualStudioKit(
            packageId: "Microsoft.VisualStudio.Professional", bootstrapperFileName: "vs_Professional.exe", workloads: ws))
        XCTAssertEqual(kit.map(\.name), ["Build-VSLayout.ps1", "Install-VSOffline.ps1", "Detect-VS.ps1", "Build-OfflineIntunePackage.ps1", "README.md"])
        let all = kit.map(\.content).joined()
        XCTAssertTrue(all.contains("--layout"))
        XCTAssertTrue(all.contains("--noWeb"))
        XCTAssertTrue(all.contains("PrepareOnly"))
        XCTAssertTrue(all.contains("New-IntuneWinPackage"))
        XCTAssertTrue(all.contains("Microsoft.VisualStudio.Product.Professional"))
        XCTAssertTrue(all.contains("Microsoft.VisualStudio.Workload.ManagedDesktop"))
    }

    func testNonVisualStudioAndUnsafeInputRejected() {
        XCTAssertNil(OfflineKitGenerator.visualStudioKit(packageId: "7zip.7zip", bootstrapperFileName: "a.exe", workloads: ws))
        XCTAssertNil(OfflineKitGenerator.visualStudioKit(packageId: "Microsoft.VisualStudio.Community", bootstrapperFileName: "a.exe'; calc", workloads: ws))
        XCTAssertNil(OfflineKitGenerator.visualStudioKit(packageId: "Microsoft.VisualStudio.Community", bootstrapperFileName: "a.exe", workloads: ["x y"]))
    }

    func testWriteCreatesFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try OfflineKitGenerator.write([.init(name: "a.txt", content: "x")], to: dir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls[0].path))
        XCTAssertEqual(urls[0].deletingLastPathComponent().lastPathComponent, "OfflineKit")
    }
}
