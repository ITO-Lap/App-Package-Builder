import Foundation

/// Finds `.app` bundles in a folder and inspects each with the same
/// `AppInspectionService` the single-app flow uses.
final class FleetScanner {
    private let inspection: AppInspectionServicing
    private let fileManager: FileManager

    init(inspection: AppInspectionServicing = AppInspectionService(), fileManager: FileManager = .default) {
        self.inspection = inspection
        self.fileManager = fileManager
    }

    /// Top-level `.app` bundles plus those one folder down (for vendor and
    /// Utilities folders). Deeper nesting is deliberately not walked.
    func appURLs(in directory: URL) -> [URL] {
        guard let top = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        var result: [URL] = []
        for url in top.sorted(by: { $0.path < $1.path }) {
            if url.pathExtension == "app" {
                result.append(url)
            } else if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                      let inner = try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                result += inner.filter { $0.pathExtension == "app" }.sorted { $0.path < $1.path }
            }
        }
        return result
    }

    func scanApp(at url: URL) async -> Result<FleetAppEntry, FleetScanFailure> {
        do {
            let signature = try await inspection.inspectSignature(appPath: url)
            let extensions = await inspection.detectSystemExtensions(appPath: url)
            let items = await inspection.detectBackgroundItems(appPath: url)
            return .success(FleetAppEntry(signature: signature, extensions: extensions, backgroundItems: items))
        } catch {
            return .failure(FleetScanFailure(path: url.path, message: error.localizedDescription))
        }
    }
}
