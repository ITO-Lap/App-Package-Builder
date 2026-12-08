import XCTest
@testable import AppPackageBuilder

@MainActor
final class IntuneSignInTests: XCTestCase {
    /// A session whose `connect` never answers until `stop()` is called, like a
    /// browser window nobody completes.
    final class HangingSession: IntuneSessioning, @unchecked Sendable {
        var stopped = false
        var lastArgs: [String: Any] = [:]
        private var cont: CheckedContinuation<Data, Error>?
        func request(op: String, args: [String: Any], onLog: @escaping @Sendable (String) -> Void) async throws -> Data {
            lastArgs = args
            return try await withCheckedThrowingContinuation { cont = $0 }
        }
        func stop() { stopped = true; cont?.resume(throwing: IntuneSessionError.workerExited); cont = nil }
    }

    private func makeVM(_ session: IntuneSessioning, timeout: TimeInterval = 180) -> IntuneViewModel {
        let vm = IntuneViewModel(session: session, defaults: UserDefaults(suiteName: "intune-s-\(UUID().uuidString)")!,
                                 signInTimeout: timeout, hostResolver: { _ in true })
        vm.username = "me@contoso.com"
        return vm
    }

    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testSignInTimesOutWithAClearMessageAndStopsTheWorker() async {
        let session = HangingSession()
        let vm = makeVM(session, timeout: 0.1)
        vm.connect()
        await waitUntil { vm.errorMessage != nil }
        XCTAssertTrue(session.stopped)
        XCTAssertEqual(vm.connection, .disconnected)
        XCTAssertTrue(vm.errorMessage?.contains("timed out") == true)
        XCTAssertFalse(vm.isBusy)
    }

    func testCancelSignInEndsQuietlyWithoutAnError() async {
        let session = HangingSession()
        let vm = makeVM(session)
        vm.connect()
        await waitUntil { vm.connection == .connecting && session.lastArgs["mode"] != nil }
        vm.cancelSignIn()
        await waitUntil { !vm.isBusy }
        XCTAssertTrue(session.stopped)
        XCTAssertEqual(vm.connection, .disconnected)
        XCTAssertNil(vm.errorMessage)
        XCTAssertTrue(vm.logLines.contains { $0.contains("cancelled") })
    }

    func testInteractiveSignInPassesAnOptionalClientId() async {
        let session = HangingSession()
        let vm = makeVM(session)
        vm.clientId = "my-app-id"
        vm.connect()
        await waitUntil { session.lastArgs["mode"] != nil }
        XCTAssertEqual(session.lastArgs["clientId"] as? String, "my-app-id")
        vm.cancelSignIn()
    }

    func testFriendlyMessagesTellTheUserWhatToDo() {
        let cases: [(String, String)] = [
            ("AADSTS65001: The user or administrator has not consented", "admin consent"),
            ("AADSTS7000215: Invalid client secret provided", "secret"),
            ("AADSTS700016: Application not found in the directory", "Client ID was not found"),
            ("AADSTS53003: Access has been blocked by Conditional Access policies", "Conditional Access"),
            ("AADSTS50076: due to a configuration change, you must use multi-factor authentication", "Multi-factor"),
            ("AADSTS50126: Error validating credentials", "rejected"),
            ("Response status code does not indicate success: 403 (Forbidden)", "lacks permission"),
            ("A task was canceled.", "cancelled"),
        ]
        for (raw, expected) in cases {
            let message = IntuneViewModel.friendlySignInError(raw)
            XCTAssertTrue(message.localizedCaseInsensitiveContains(expected), "\(raw) -> \(message)")
            XCTAssertTrue(message.contains(raw.split(separator: "\n").first.map(String.init) ?? raw), "original detail is kept")
        }
    }

    func testUnknownErrorsPassThroughUnchanged() {
        XCTAssertEqual(IntuneViewModel.friendlySignInError("something odd"), "something odd")
    }
}
