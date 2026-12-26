import Core
import Foundation
import Synchronization

/// One warm geometry worker: sends it requests one at a time, in the order they were made, and
/// starts it again when it has died. docs/worker-protocol.md is the contract.
actor WorkerClient {
    static let protocolVersion = 1

    /// What the worker said when a request did not work.
    struct ErrorReply: Error, Decodable {
        var error: String?
        var trace: String?
        /// `build`, `slice`, `request` or `internal`. The prototype's worker does not send it.
        var kind: String?

        var message: String { abbreviatingHome(error ?? "the worker gave no reason") }
    }

    /// The request took too long and its worker was stopped.
    struct TimedOut: Error {
        var limit: Duration
    }

    struct Reply<Value: Sendable>: Sendable {
        var value: Value
        /// Which start of the worker answered. A later one remembers nothing an earlier one built.
        var launch: Int
    }

    /// What the worker is for, which decides what it may do.
    enum Role: Sendable {
        /// Runs design code and reads model files, so it runs inside the sandbox.
        case designs(WorkerSandbox)
        /// Starts Bambu Studio, which does not work inside a sandbox. It is outside, and takes no
        /// request but a slice.
        case slicing
        /// Reads a sliced file layer by layer, and nothing else. Inside the sandbox, because the file
        /// can be made from someone else's project; `nil` is outside it, for tests with a stand-in.
        case layers(WorkerSandbox?)
        /// Any request, outside the sandbox: for tests whose worker is a stand-in that runs no design.
        case standIn
    }

    private let configuration: EngineConfiguration
    private let design: DesignLocation
    nonisolated let role: Role
    /// A folder of the app's own for files it exchanges with the worker.
    private let scratch: URL
    /// Whether cancelling a request in progress stops the worker. True for slices, which are long
    /// and pointless once the part has changed. A cancelled rebuild is left to finish, because a
    /// new worker costs more than the rebuild does.
    private let stopsWhenCancelled: Bool

    private var process: ChildProcess?
    private var launches = 0
    private var lastID = 0
    private var busy = false
    private var isShutDown = false
    /// Finishes when every request made so far has.
    private var queue: Task<Void, Never>?

    init(role: Role, design: DesignLocation, configuration: EngineConfiguration, scratch: URL, stopsWhenCancelled: Bool = false) {
        self.role = role
        self.design = design
        self.configuration = configuration
        self.scratch = scratch
        self.stopsWhenCancelled = stopsWhenCancelled
    }

    /// The running worker's process id, for tests.
    var processID: pid_t? { process.flatMap { $0.isUsable ? $0.pid : nil } }

    /// Starts the worker if it is not running. Returns which start it is.
    @discardableResult
    func start() async throws -> Int {
        try await enqueue { client in
            _ = try await client.runningProcess()
            return client.launches
        }
    }

    /// Sends one request and decodes its reply. Throws `ErrorReply`, `TimedOut`, `EngineError`, or
    /// `CancellationError` if the caller was cancelled before the request was answered.
    func request<Value: Decodable & Sendable>(
        _ operation: WorkerOperation, _ fields: [String: JSONValue], limit: Duration, as: Value.Type = Value.self
    ) async throws -> Reply<Value> {
        if case .slicing = role, operation != .slice {
            throw EngineError.requestFailed(message: "The slicing worker is not sandboxed, so it only slices.")
        }
        if case .layers = role, operation != .layers { throw EngineError.requestFailed(message: "The reader of layers does nothing else.") }
        return try await enqueue { client in
            let line = try await client.exchange(operation, fields, limit: limit)
            do {
                return Reply(value: try JSONDecoder().decode(Value.self, from: line), launch: client.launches)
            } catch {
                throw EngineError.invalidReply("\(operation.rawValue): \(Self.describe(error))")
            }
        }
    }

    /// Stops the worker: politely if it is idle, at once if it is busy. Every later request fails.
    func shutDown() async {
        isShutDown = true
        guard let process, process.isUsable else { return }
        if busy {
            process.terminate()
        } else {
            _ = await nextLine(of: process, limit: .seconds(2)) {
                process.write(Data("{\"op\":\"quit\"}\n".utf8))
                process.closeInput()
            }
        }
        self.process = nil
    }

    // MARK: inside

    private func enqueue<Value: Sendable>(_ body: @escaping @Sendable (isolated WorkerClient) async throws -> Value) async throws -> Value {
        let earlier = queue
        let work = Task {
            await earlier?.value
            try Task.checkCancellation()
            self.busy = true
            defer { self.busy = false }
            return try await body(self)
        }
        queue = Task { _ = await work.result }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    private func exchange(_ operation: WorkerOperation, _ fields: [String: JSONValue], limit: Duration) async throws -> Data {
        lastID += 1
        let id = lastID
        var message = fields
        message["id"] = .number(Double(id))
        message["op"] = .string(operation.rawValue)
        let line = try JSONValue.object(message).data() + Data("\n".utf8)

        let process = try await runningProcess()
        // A write that fails means the process has ended, which the next line reports.
        let (answer, timedOut) = await nextLine(of: process, limit: limit) { process.write(line) }
        guard let answer else {
            if timedOut { throw TimedOut(limit: limit) }
            if stopsWhenCancelled { try Task.checkCancellation() }
            throw stopped(process)
        }

        struct Envelope: Decodable {
            var id: Int?
            var ok: Bool
        }
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: answer)
            guard envelope.id == id else { throw EngineError.invalidReply("an answer to a different request") }
        } catch {
            // Nothing it says after this can be matched to a request.
            process.terminate()
            if error is EngineError { throw error }
            throw EngineError.invalidReply("\(operation.rawValue): \(Self.describe(error))")
        }
        guard envelope.ok else { throw try JSONDecoder().decode(ErrorReply.self, from: answer) }
        return answer
    }

    /// The worker, started and ready for a request.
    private func runningProcess() async throws -> ChildProcess {
        if isShutDown { throw EngineError.workerStopped(detail: "The design was closed.") }
        if let process, process.isUsable { return process }
        let python = try configuration.locate(.python)
        let process: ChildProcess
        do {
            let launch = try launch(of: python)
            process = try ChildProcess(
                executable: launch.executable, arguments: launch.arguments, environment: launch.environment,
                workingFolder: design.workingFolder)
        } catch let problem as WorkerSandbox.Unavailable {
            throw EngineError.workerStopped(detail: problem.message)
        } catch {
            throw EngineError.workerStopped(detail: "It could not be started in \(abbreviatingHome(design.workingFolder.path)): \(error.localizedDescription)")
        }
        self.process = process
        launches += 1

        struct Ready: Decodable {
            var ready: Bool
            var `protocol`: Int?
        }
        let (line, timedOut) = await nextLine(of: process, limit: configuration.timeLimits.start)
        guard let line else {
            if timedOut { throw EngineError.workerStopped(detail: "It was not ready within \(Self.text(configuration.timeLimits.start)).") }
            if stopsWhenCancelled { try Task.checkCancellation() }
            if sandbox != nil, let refusal = WorkerSandbox.refusal(in: process.errorTail) {
                throw EngineError.workerStopped(detail: refusal.message)
            }
            throw stopped(process)
        }
        guard let ready = try? JSONDecoder().decode(Ready.self, from: line), ready.ready else {
            process.terminate()
            throw EngineError.invalidReply("it did not say it was ready")
        }
        // The prototype's worker sends no version and speaks version 1.
        if let version = ready.protocol, version != Self.protocolVersion {
            process.terminate()
            throw EngineError.invalidReply("the toolkit speaks version \(version) of the worker protocol and this app speaks version \(Self.protocolVersion)")
        }
        return process
    }

    private var sandbox: WorkerSandbox? {
        switch role {
        case .designs(let sandbox): sandbox
        case .layers(let sandbox): sandbox
        case .slicing, .standIn: nil
        }
    }

    private func launch(of python: URL) throws -> WorkerSandbox.Launch {
        let module = if case .layers = role { configuration.layerReaderArguments } else { configuration.workerArguments }
        let arguments = configuration.pythonFlags + module
        var launch = if let sandbox {
            try sandbox.launch(
                python: python, arguments: arguments, design: design,
                bambuStudio: configuration.bambuStudio, scratch: scratch)
        } else {
            WorkerSandbox.Launch(
                executable: python, arguments: arguments, environment: ProcessInfo.processInfo.environment)
        }
        // The working folder has a printer.toml that names a Bambu Studio too, but designs and
        // agents can write there, and the slicing worker starts the program outside the sandbox.
        launch.environment[EngineConfiguration.Variable.bambuStudio] = configuration.bambuStudio.path
        return launch
    }

    /// The worker's next line, or `nil` if it ended first. Stops the worker when time runs out.
    ///
    /// `writing` is what to write to it first. That takes as long as the worker does not read, so
    /// it is done on another thread, where it holds up neither the time limit nor `shutDown`.
    private func nextLine(
        of process: ChildProcess, limit: Duration, after writing: (@Sendable () -> Void)? = nil
    ) async -> (line: Data?, timedOut: Bool) {
        let timedOut = Flag()
        let timer = Task {
            try await Task.sleep(for: limit)
            timedOut.set()
            process.terminate()
        }
        defer { timer.cancel() }
        if let writing { DispatchQueue.global().async(execute: writing) }
        let line = await withTaskCancellationHandler {
            let line = await process.nextLine()
            // Output that stops in the middle of a line may be an answer that only lacks its line
            // break. If it is not whole, the worker died while writing it, and that is what to say.
            if let line, process.endedMidLine, (try? JSONValue(data: line)) == nil { return await process.nextLine() }
            return line
        } onCancel: {
            if stopsWhenCancelled { process.terminate() }
        }
        return (line, timedOut.isSet)
    }

    private func stopped(_ process: ChildProcess) -> EngineError {
        if isShutDown { return .workerStopped(detail: "The design was closed.") }
        return .workerStopped(detail: abbreviatingHome(process.errorTail))
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): "it has no \"\(key.stringValue)\""
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            "\"\(context.codingPath.map(\.stringValue).joined(separator: "."))\" is not what the protocol says"
        default: "it is not valid JSON"
        }
    }

    static func text(_ limit: Duration) -> String {
        limit.formatted(.units(allowed: [.minutes, .seconds, .milliseconds], width: .wide))
    }
}

private final class Flag: Sendable {
    private let value = Atomic(false)
    var isSet: Bool { value.load(ordering: .acquiring) }
    func set() { value.store(true, ordering: .releasing) }
}
