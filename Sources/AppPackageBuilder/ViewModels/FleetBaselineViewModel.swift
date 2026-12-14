import Foundation
import SwiftUI
import AppKit

@MainActor
final class FleetBaselineViewModel: ObservableObject {
    @Published var entries: [FleetAppEntry] = []
    @Published var failures: [FleetScanFailure] = []
    @Published var findings: [FleetFinding] = []
    @Published var isScanning = false
    @Published var progressText = ""
    @Published var scannedDirectory: String?
    @Published var scannedAt: Date?
    @Published var errorMessage: String?
    @Published var lastExportURLs: [URL] = []

    private let scanner: FleetScanner
    private var scanTask: Task<Void, Never>?

    init(scanner: FleetScanner = FleetScanner()) {
        self.scanner = scanner
    }

    var matrix: [FleetServiceRow] {
        FleetAnalyzer.serviceMatrix(for: entries)
    }

    func chooseFolderAndScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Scan"
        panel.message = "Choose a folder of applications to baseline."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        startScan(directory: url)
    }

    func startScan(directory: URL) {
        scanTask?.cancel()
        entries = []
        failures = []
        findings = []
        errorMessage = nil
        lastExportURLs = []
        scannedDirectory = directory.path
        isScanning = true

        scanTask = Task { [self, scanner] in
            let urls = scanner.appURLs(in: directory)
            var found: [FleetAppEntry] = []
            var failed: [FleetScanFailure] = []

            for (index, url) in urls.enumerated() {
                if Task.isCancelled { break }
                progressText = "Scanning \(index + 1) of \(urls.count): \(url.lastPathComponent)"
                switch await scanner.scanApp(at: url) {
                case .success(let entry): found.append(entry)
                case .failure(let failure): failed.append(failure)
                }
            }

            entries = found.sorted { lhs, rhs in
                lhs.exposureScore != rhs.exposureScore ? lhs.exposureScore > rhs.exposureScore : lhs.signature.appName < rhs.signature.appName
            }
            failures = failed
            findings = FleetAnalyzer.findings(for: found)
            scannedAt = Date()
            isScanning = false
            progressText = Task.isCancelled ? "Scan cancelled." : "Scanned \(found.count) app(s)."
            if urls.isEmpty { errorMessage = "No applications were found in that folder." }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    /// Writes a CSV and a Markdown report, named with the scan time so
    /// nothing is overwritten.
    func export(to directory: URL) {
        errorMessage = nil
        lastExportURLs = []
        guard let scannedAt, let scannedDirectory else { return }

        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let base = "fleet-baseline-\(stamp.string(from: scannedAt))"
        let csvURL = directory.appendingPathComponent("\(base).csv")
        let markdownURL = directory.appendingPathComponent("\(base).md")

        guard !FileManager.default.fileExists(atPath: csvURL.path), !FileManager.default.fileExists(atPath: markdownURL.path) else {
            errorMessage = "\(base) already exists at that location. Choose a different location."
            return
        }
        let result = FleetScanResult(directory: scannedDirectory, scannedAt: scannedAt, entries: entries, failures: failures)
        do {
            try FleetAnalyzer.csv(entries).write(to: csvURL, atomically: true, encoding: .utf8)
            try FleetAnalyzer.markdown(result, findings: findings).write(to: markdownURL, atomically: true, encoding: .utf8)
            lastExportURLs = [csvURL, markdownURL]
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
