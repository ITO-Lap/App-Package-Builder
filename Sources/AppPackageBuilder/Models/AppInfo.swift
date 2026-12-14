import Foundation

/// Single source of truth for the name, version and developer details shown in
/// Settings ▸ About, the About panel and the Help window.
enum AppInfo {
    static let name = "App Package Builder"
    static let developer = "Avinash Kumar Verma"
    static let developerEmail = "aksocl@gmail.com"
    static let supportMailURL = URL(string: "mailto:\(developerEmail)?subject=App%20Package%20Builder%20support")!

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    static var versionDisplay: String { "\(version) (build \(build))" }
}
