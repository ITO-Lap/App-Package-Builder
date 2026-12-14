import XCTest
@testable import AppPackageBuilder

final class AppInfoTests: XCTestCase {
    func testDeveloperDetails() {
        XCTAssertEqual(AppInfo.name, "App Package Builder")
        XCTAssertEqual(AppInfo.developer, "Avinash Kumar Verma")
        XCTAssertEqual(AppInfo.developerEmail, "aksocl@gmail.com")
        XCTAssertEqual(AppInfo.supportMailURL.scheme, "mailto")
        XCTAssertTrue(AppInfo.supportMailURL.absoluteString.contains("aksocl@gmail.com"))
    }

    func testGuideSectionsAreUniqueAndNonEmpty() {
        let ids = UserGuide.sections.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertFalse(ids.contains("about"))
        XCTAssertTrue(UserGuide.sections.allSatisfy { !$0.blocks.isEmpty })
    }
}
