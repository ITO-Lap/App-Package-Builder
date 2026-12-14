import Foundation

/// Reads sandbox and hardened-runtime entitlements as a second source of
/// evidence for which protected services an app uses. Info.plist usage keys
/// remain the primary source; an entitlement only adds a service the
/// Info.plist did not mention.
enum EntitlementEvidence {

    static let entitlementToService: [String: PPPCService] = [
        "com.apple.security.device.camera": .camera,
        "com.apple.security.device.audio-input": .microphone,
        "com.apple.security.personal-information.calendars": .calendar,
        "com.apple.security.personal-information.addressbook": .contacts,
        "com.apple.security.personal-information.photos-library": .photos,
        "com.apple.security.device.bluetooth": .bluetooth,
        "com.apple.security.automation.apple-events": .appleEvents
    ]

    /// `codesign -d --entitlements :- <app>` prints the entitlements plist,
    /// sometimes preceded by other text. Returns services whose entitlement
    /// is set to true, in `PPPCService.allCases` order. Unreadable output
    /// yields an empty list rather than an error.
    static func services(fromCodesignOutput output: String) -> [PPPCService] {
        guard let start = output.range(of: "<?xml") ?? output.range(of: "<plist") else { return [] }
        let data = Data(output[start.lowerBound...].utf8)
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return []
        }
        let found = Set(entitlementToService.compactMap { key, service -> PPPCService? in
            (plist[key] as? Bool) == true ? service : nil
        })
        return PPPCService.allCases.filter { found.contains($0) }
    }
}
