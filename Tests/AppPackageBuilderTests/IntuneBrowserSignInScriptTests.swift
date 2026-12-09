import XCTest

/// Runs Tests/Scripts/test-intune-signin.ps1, which drives the worker's browser
/// sign-in against a fake browser and a fake token endpoint on localhost.
final class IntuneBrowserSignInScriptTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func findPwsh() -> String? {
        let cache = Self.repoRoot.appendingPathComponent(".runtime-cache")
        let arch = ProcessInfo.processInfo.machineHardwareName == "arm64" ? "arm64" : "x64"
        let candidates = [
            cache.appendingPathComponent("pwsh-osx-\(arch)/pwsh").path,
            "/opt/homebrew/bin/pwsh", "/usr/local/bin/pwsh"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func testBrowserSignInFlowAgainstFakeEndpoints() throws {
        guard let pwsh = findPwsh() else { throw XCTSkip("PowerShell 7 is not available") }
        let script = Self.repoRoot.appendingPathComponent("Tests/Scripts/test-intune-signin.ps1").path
        let worker = Self.repoRoot.appendingPathComponent("Sources/AppPackageBuilder/Resources/Scripts/wintuner-intune-session.ps1").path

        let process = Process()
        process.executableURL = URL(fileURLWithPath: pwsh)
        process.arguments = ["-NoLogo", "-NoProfile", "-NonInteractive", "-File", script, worker]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let deadline = Date().addingTimeInterval(90)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
        if process.isRunning { process.terminate(); XCTFail("sign-in script timed out") }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, output)
        XCTAssertTrue(output.contains("ALL PASSED"), output)
    }
}

private extension ProcessInfo {
    var machineHardwareName: String {
        var info = utsname(); uname(&info)
        return withUnsafePointer(to: &info.machine) { $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) } }
    }
}
