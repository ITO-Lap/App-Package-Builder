import XCTest
@testable import AppPackageBuilder

final class IntuneWorkerMessageTests: XCTestCase {
    func testParsesLogResultAndRaw() {
        XCTAssertEqual(IntuneWorkerMessage.parse(#"{"id":"1","type":"log","message":"hi"}"#), .log(id: "1", message: "hi"))
        guard case .result(let id, let ok, let data, _) = IntuneWorkerMessage.parse(#"{"id":"2","type":"result","ok":true,"data":{"a":1}}"#) else {
            return XCTFail("expected result")
        }
        XCTAssertEqual(id, "2"); XCTAssertTrue(ok); XCTAssertNotNil(data)
        XCTAssertEqual(IntuneWorkerMessage.parse(#"{"id":"3","type":"result","ok":false,"error":"nope"}"#),
                       .result(id: "3", ok: false, data: nil, error: "nope"))
        XCTAssertEqual(IntuneWorkerMessage.parse("WARNING: something"), .raw("WARNING: something"))
    }
}

final class IntuneSessionServiceTests: XCTestCase {
    /// A fake worker: answers every request line with an echo of its op.
    private func fakeWorker() throws -> IntuneSessionService {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("w.sh")
        try """
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -E 's/.*"id":"([^"]*)".*/\\1/')
          op=$(printf '%s' "$line" | sed -E 's/.*"op":"([^"]*)".*/\\1/')
          echo "noise line"
          printf '{"id":"%s","type":"log","message":"working on %s"}\\n' "$id" "$op"
          if [ "$op" = "fail" ]; then
            printf '{"id":"%s","type":"result","ok":false,"error":"boom"}\\n' "$id"
          elif [ "$op" = "die" ]; then
            exit 3
          else
            printf '{"id":"%s","type":"result","ok":true,"data":{"op":"%s"}}\\n' "$id" "$op"
          fi
        done
        """.write(to: script, atomically: true, encoding: .utf8)
        return IntuneSessionService(launch: .init(executable: "/bin/bash", arguments: [script.path], environment: nil))
    }

    func testRoundTripLogsAndFailure() async throws {
        let service = try fakeWorker()
        defer { service.stop() }
        final class Lines: @unchecked Sendable { var v: [String] = []; let l = NSLock()
            func add(_ s: String) { l.lock(); v.append(s); l.unlock() } }
        let lines = Lines()
        let data = try await service.request(op: "ping", args: [:]) { lines.add($0) }
        XCTAssertEqual((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["op"] as? String, "ping")
        XCTAssertTrue(lines.v.contains("working on ping"))
        do {
            _ = try await service.request(op: "fail", args: [:]) { _ in }
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? IntuneSessionError, .remote("boom"))
        }
    }

    func testWorkerDeathFailsPendingRequestAndRestarts() async throws {
        let service = try fakeWorker()
        defer { service.stop() }
        do {
            _ = try await service.request(op: "die", args: [:]) { _ in }
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? IntuneSessionError, .workerExited)
        }
        let data = try await service.request(op: "again", args: [:]) { _ in }
        XCTAssertFalse(data.isEmpty)
    }
}

@MainActor
final class IntuneViewModelTests: XCTestCase {
    final class FakeSession: IntuneSessioning, @unchecked Sendable {
        var calls: [(String, [String: Any])] = []
        var responses: [String: Data] = [:]
        var stopped = false
        func request(op: String, args: [String: Any], onLog: @escaping @Sendable (String) -> Void) async throws -> Data {
            calls.append((op, args))
            return responses[op] ?? Data("{}".utf8)
        }
        func stop() { stopped = true }
    }

    private func connected(_ fake: FakeSession) async -> IntuneViewModel {
        let vm = IntuneViewModel(session: fake, defaults: UserDefaults(suiteName: "intune-t-\(UUID().uuidString)")!, hostResolver: { _ in true })
        vm.mode = .secret
        vm.tenantId = "tenant-1"; vm.clientId = "client-1"; vm.clientSecret = "s3cret"
        vm.connect()
        for _ in 0..<50 where !vm.isConnected { try? await Task.sleep(nanoseconds: 20_000_000) }
        return vm
    }

    func testConnectSendsSecretOnlyInRequestAndClearsIt() async {
        let fake = FakeSession()
        fake.responses["listApps"] = Data(#"{"apps":[]}"#.utf8)
        let vm = await connected(fake)
        XCTAssertTrue(vm.isConnected)
        XCTAssertEqual(fake.calls.first?.0, "connect")
        XCTAssertEqual(fake.calls.first?.1["clientSecret"] as? String, "s3cret")
        XCTAssertEqual(vm.clientSecret, "")
        XCTAssertFalse(vm.logLines.joined().contains("s3cret"))
    }

    func testUpdateRequiresConfirmationAndUpdateAvailable() async {
        let fake = FakeSession()
        fake.responses["listApps"] = Data(#"{"apps":[{"graphId":"g1","packageId":"7zip.7zip","name":"7-Zip","currentVersion":"1","latestVersion":"2","updateAvailable":true,"assigned":true,"architecture":"X64","context":"System"}]}"#.utf8)
        let vm = await connected(fake)
        for _ in 0..<50 where vm.apps.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(vm.apps.count, 1)
        let before = fake.calls.count
        vm.requestUpdate(vm.apps[0])
        XCTAssertEqual(vm.pendingAction, .update(vm.apps[0]))
        XCTAssertEqual(fake.calls.count, before, "nothing may be sent before confirmation")
        vm.cancelPending()
        XCTAssertNil(vm.pendingAction)
        XCTAssertEqual(fake.calls.count, before)

        let current = IntuneApp(graphId: "g2", packageId: "a.b", name: "A", currentVersion: "1", latestVersion: "1",
                                updateAvailable: false, assigned: false, architecture: "X64", context: "System")
        vm.requestUpdate(current)
        XCTAssertNil(vm.pendingAction)
    }

    private func makeLayout(_ root: URL, app: String = "7-Zip", id: String = "7zip.7zip", version: String = "9.9.9") throws {
        let dir = root.appendingPathComponent("\(app)/\(id)/\(version)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("win32LobApp.json"))
    }

    func testScanFindsWinTunerLayoutAtAnyDepthAndDerivesRoot() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try makeLayout(base)                                   // <base>/<App>/<id>/<ver> (what the packager writes)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("junk/dir"), withIntermediateDirectories: true)
        let found = LocalPackage.scan(base: base.path)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].packageId, "7zip.7zip")
        XCTAssertEqual(found[0].version, "9.9.9")
        XCTAssertEqual(URL(fileURLWithPath: found[0].root).lastPathComponent, "7-Zip")
        XCTAssertTrue(found[0].root.hasSuffix(base.lastPathComponent + "/7-Zip"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: found[0].folder.path))
    }

    func testUploadNeedsSelectionAndSendsDiscoveredRootAfterConfirm() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fake = FakeSession()
        fake.responses["listApps"] = Data(#"{"apps":[]}"#.utf8)
        let vm = await connected(fake)
        vm.packagesRoot = base.path
        vm.scanLocalPackages()
        vm.requestUpload()
        XCTAssertNil(vm.pendingAction); XCTAssertNotNil(vm.errorMessage)   // nothing to upload yet

        try makeLayout(base)
        vm.scanLocalPackages()
        XCTAssertEqual(vm.localPackages.count, 1)
        vm.requestUpload()
        XCTAssertNotNil(vm.pendingAction)
        XCTAssertFalse(fake.calls.contains { $0.0 == "deploy" }, "no upload before confirmation")
        vm.confirmPending()
        for _ in 0..<50 where !fake.calls.contains(where: { $0.0 == "deploy" }) { try await Task.sleep(nanoseconds: 20_000_000) }
        let deploy = fake.calls.first { $0.0 == "deploy" }
        XCTAssertEqual(deploy?.1["packageId"] as? String, "7zip.7zip")
        XCTAssertEqual((deploy?.1["rootFolder"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }, "7-Zip")
        XCTAssertNil(deploy?.1["graphId"])
    }

    func testDnsFailureShortCircuitsBeforeSignIn() async {
        let fake = FakeSession()
        let vm = IntuneViewModel(session: fake, defaults: UserDefaults(suiteName: "intune-t-\(UUID().uuidString)")!, hostResolver: { _ in false })
        vm.username = "a@b.com"
        vm.connect()
        for _ in 0..<50 where vm.errorMessage == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(vm.errorMessage, IntuneViewModel.dnsHelp)
        XCTAssertTrue(fake.calls.isEmpty, "no worker request when DNS is broken")
        XCTAssertEqual(vm.connection, .disconnected)
        XCTAssertFalse(vm.isBusy)
    }

    func testSettingsPersistWithoutSecret() {
        let suite = "intune-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let a = IntuneViewModel(session: FakeSession(), defaults: d)
        XCTAssertTrue(a.isUnconfigured)
        a.mode = .secret; a.tenantId = "t"; a.clientId = "c"; a.clientSecret = "topsecret"
        let b = IntuneViewModel(session: FakeSession(), defaults: d)
        XCTAssertEqual(b.mode, .secret); XCTAssertEqual(b.tenantId, "t"); XCTAssertEqual(b.clientId, "c")
        XCTAssertEqual(b.clientSecret, "")
        XCTAssertFalse(d.dictionaryRepresentation().values.contains { "\($0)".contains("topsecret") })
        b.resetSavedSettings()
        XCTAssertTrue(IntuneViewModel(session: FakeSession(), defaults: d).isUnconfigured)
    }

    func testDisconnectStopsSession() async {
        let fake = FakeSession()
        fake.responses["listApps"] = Data(#"{"apps":[]}"#.utf8)
        let vm = await connected(fake)
        vm.disconnect()
        XCTAssertTrue(fake.stopped); XCTAssertFalse(vm.isConnected)
    }
}
