import Foundation

enum IntuneSessionError: LocalizedError, Equatable {
    case workerNotFound
    case launchFailed(String)
    case workerExited
    case remote(String)
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .workerNotFound: return "The bundled Intune worker script was not found."
        case .launchFailed(let why): return "Could not start PowerShell/WinTuner: \(why)"
        case .workerExited: return "The PowerShell session ended unexpectedly. Sign in again."
        case .remote(let message): return message
        case .invalidResponse: return "Unexpected response from the PowerShell session."
        }
    }
}

/// A request/response channel to the long-lived WinTuner worker.
protocol IntuneSessioning: AnyObject {
    func request(op: String, args: [String: Any], onLog: @escaping @Sendable (String) -> Void) async throws -> Data
    func stop()
}

/// Runs the bundled worker through the bridge script (`session` action) so
/// PowerShell/WinTuner discovery matches the packaging flow. WinTuner's
/// sign-in lives inside that one process, so it stays alive until `stop()`.
/// Requests are JSON lines on stdin; secrets travel only over that pipe —
/// never argv or the environment — and are never logged.
final class IntuneSessionService: IntuneSessioning, @unchecked Sendable {

    struct LaunchSpec {
        var executable: String
        var arguments: [String]
        var environment: [String: String]?
    }

    private final class Pending {
        let continuation: CheckedContinuation<Data, Error>
        let onLog: @Sendable (String) -> Void
        init(_ c: CheckedContinuation<Data, Error>, _ l: @escaping @Sendable (String) -> Void) {
            continuation = c; onLog = l
        }
    }

    private let launchOverride: LaunchSpec?
    private let lock = NSLock()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var pending: [String: Pending] = [:]
    private var buffer = Data()
    private var errBuffer = Data()
    private var counter = 0

    init(launch: LaunchSpec? = nil) {
        self.launchOverride = launch
    }

    deinit { stop() }

    private func resolveLaunch() throws -> LaunchSpec {
        if let launchOverride { return launchOverride }
        func url(_ name: String, _ ext: String) -> URL? {
            Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Scripts")
                ?? Bundle.module.url(forResource: name, withExtension: ext)
        }
        guard let bridge = url("setup-winget-packager-macos", "sh"),
              let worker = url("wintuner-intune-session", "ps1") else {
            throw IntuneSessionError.workerNotFound
        }
        return LaunchSpec(
            executable: "/bin/bash",
            arguments: [bridge.path, "session", "--worker", worker.path],
            environment: WinTunerCommandRunner.environment(plainText: true)
        )
    }

    private func ensureStarted() throws {
        lock.lock(); defer { lock.unlock() }
        if let process, process.isRunning { return }
        signal(SIGPIPE, SIG_IGN)
        let spec = try resolveLaunch()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: spec.executable)
        p.arguments = spec.arguments
        if let env = spec.environment { p.environment = env }
        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        buffer = Data(); errBuffer = Data()

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.consume(d, isError: false)
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            self?.consume(d, isError: true)
        }
        p.terminationHandler = { [weak self] proc in
            self?.workerEnded(proc)
        }
        do { try p.run() } catch {
            throw IntuneSessionError.launchFailed(error.localizedDescription)
        }
        process = p
        stdinHandle = inPipe.fileHandleForWriting
    }

    private func consume(_ data: Data, isError: Bool) {
        var lines: [String] = []
        lock.lock()
        if isError { errBuffer.append(data) } else { buffer.append(data) }
        while true {
            let source = isError ? errBuffer : buffer
            guard let nl = source.firstIndex(of: 0x0A) else { break }
            let lineData = source[source.startIndex..<nl]
            let rest = Data(source[source.index(after: nl)...])
            if isError { errBuffer = rest } else { buffer = rest }
            lines.append(String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        lock.unlock()
        for line in lines where !line.isEmpty { handle(line, isError: isError) }
    }

    private func handle(_ line: String, isError: Bool) {
        let clean = AnsiStripper.strip(line)
        if isError {
            broadcast(clean)
            return
        }
        switch IntuneWorkerMessage.parse(line) {
        case .log(let id, let message):
            lock.lock(); let p = pending[id]; lock.unlock()
            p?.onLog(message)
        case .raw(let text):
            broadcast(AnsiStripper.strip(text))
        case .result(let id, let ok, let data, let error):
            lock.lock(); let p = pending.removeValue(forKey: id); lock.unlock()
            guard let p else { return }
            if ok { p.continuation.resume(returning: data ?? Data("{}".utf8)) }
            else { p.continuation.resume(throwing: IntuneSessionError.remote(error ?? "Unknown error")) }
        }
    }

    private func broadcast(_ line: String) {
        guard !line.contains("Write log to PowerShell failed") else { return }
        lock.lock(); let all = Array(pending.values); lock.unlock()
        all.forEach { $0.onLog(line) }
    }

    private func workerEnded(_ proc: Process) {
        lock.lock()
        let all = pending
        pending = [:]
        if process === proc { process = nil; stdinHandle = nil }
        lock.unlock()
        all.values.forEach { $0.continuation.resume(throwing: IntuneSessionError.workerExited) }
    }

    func request(op: String, args: [String: Any], onLog: @escaping @Sendable (String) -> Void) async throws -> Data {
        try ensureStarted()
        lock.lock(); counter += 1; let id = String(counter); lock.unlock()
        let payload: [String: Any] = ["id": id, "op": op, "args": args]
        guard var line = try? JSONSerialization.data(withJSONObject: payload) else {
            throw IntuneSessionError.invalidResponse
        }
        line.append(0x0A)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            lock.lock()
            pending[id] = Pending(cont, onLog)
            let handle = stdinHandle
            lock.unlock()
            guard let handle else {
                lock.lock(); pending.removeValue(forKey: id); lock.unlock()
                cont.resume(throwing: IntuneSessionError.workerExited)
                return
            }
            do { try handle.write(contentsOf: line) } catch {
                lock.lock(); let removed = pending.removeValue(forKey: id); lock.unlock()
                removed?.continuation.resume(throwing: IntuneSessionError.workerExited)
            }
        }
    }

    func stop() {
        lock.lock()
        let p = process
        let h = stdinHandle
        process = nil; stdinHandle = nil
        lock.unlock()
        try? h?.close()   // EOF makes the worker exit on its own
        if let p, p.isRunning {
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
        }
    }
}
