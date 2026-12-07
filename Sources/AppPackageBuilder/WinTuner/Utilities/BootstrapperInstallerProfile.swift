import Foundation

/// Some WinGet packages ship a tiny *bootstrapper* whose manifest silent
/// switch installs almost nothing (Visual Studio's `--quiet` installs only
/// the core editor, no workloads). This supplies sensible install arguments
/// for those, used only when the user's command has no `--override`.
enum BootstrapperInstallerProfile {

    static let visualStudioIdPrefix = "Microsoft.VisualStudio."
    private static let visualStudioEditions: Set<String> = [
        "Microsoft.VisualStudio.Community", "Microsoft.VisualStudio.Professional",
        "Microsoft.VisualStudio.Enterprise", "Microsoft.VisualStudio.BuildTools",
    ]

    /// Workloads used when the user doesn't choose any: the two most common
    /// (.NET desktop, ASP.NET/web) plus recommended components.
    static let defaultVisualStudioWorkloads = [
        "Microsoft.VisualStudio.Workload.ManagedDesktop",
        "Microsoft.VisualStudio.Workload.NetWeb",
    ]

    static func isVisualStudio(_ packageId: String) -> Bool {
        visualStudioEditions.contains { $0.caseInsensitiveCompare(packageId) == .orderedSame }
    }

    /// Arguments for an unattended, workload-complete VS install, or `nil`
    /// when `packageId` is not a known bootstrapper package.
    static func arguments(forPackageId packageId: String) -> String? {
        guard isVisualStudio(packageId) else { return nil }
        let adds = defaultVisualStudioWorkloads.map { "--add \($0)" }.joined(separator: " ")
        return "--quiet --wait --norestart --includeRecommended \(adds)"
    }
}
