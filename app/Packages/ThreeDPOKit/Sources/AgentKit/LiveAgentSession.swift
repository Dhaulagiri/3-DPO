import Core
import Foundation
import Synchronization

/// A session with a real agent: its process, and the wire that reads and writes its stream.
///
/// Everything the wire is told goes through one lock, so the events come out in the order the
/// agent's lines went in, and the lines for the agent are written in the order they were decided.
final class LiveAgentSession: AgentSession {
    /// How to start the agent's process.
    struct Command: Sendable {
        var executable: URL
        var arguments: [String]
        /// The whole environment the agent gets.
        var environment: [String: String]
        var workingFolder: URL
        /// The API key it was given, if any, to be taken out of whatever it says.
        var key: APIKey?
        /// Makes whatever the process must find when it starts.
        var prepare: @Sendable () throws -> Void = {}
        /// Told the process id as soon as there is one, before anything is written to it.
        var started: (@Sendable (pid_t) -> Void)?
        /// Removes what `prepare` made that is not kept. May be called more than once.
        var cleanUp: @Sendable () -> Void = {}
    }

    private enum Phase {
        case new, starting, ready
        /// The app closed it. Whatever the process does now is not news.
        case closed
        /// The process went by itself, or never started.
        case ended
    }

    private struct State {
        var wire: any AgentWire
        var phase = Phase.new
        var process: AgentProcess?
        /// How starting went, once known, and whoever is waiting to hear.
        var started: WireStep.Start?
        var startWaiter: CheckedContinuation<WireStep.Start, Never>?
    }

    /// How long an idle agent has to leave by itself once its input is closed.
    static let closingGrace = Duration.seconds(2)

    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let command: Command
    private let name: String
    private let startTimeLimit: Duration
    /// Where everything that passes either way is written down, when that was asked for.
    private let traffic: TrafficLog?
    private let state: Mutex<State>
    /// Writes go out one at a time and never hold up the reading.
    private let writer = DispatchQueue(label: "3dpo.agent.input")

    init(wire: any AgentWire, command: Command, startTimeLimit: Duration, traffic: TrafficLog? = nil) {
        self.traffic = traffic
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        self.command = command
        name = wire.agentName
        self.startTimeLimit = startTimeLimit
        state = Mutex(State(wire: wire))
    }

    deinit {
        state.withLock { $0.process }?.terminate()
        continuation.finish()
        command.cleanUp()
    }

    // MARK: AgentSession

    func start() async throws {
        try state.withLock { state in
            guard state.phase == .new else { throw AgentFailure(message: "\(name) has already been started.") }
            state.phase = .starting
        }
        let process: AgentProcess
        do {
            try command.prepare()
            process = try AgentProcess(
                executable: command.executable, arguments: command.arguments, environment: command.environment,
                workingFolder: command.workingFolder)
        } catch {
            let failure = (error as? AgentFailure)
                ?? AgentFailure(message: "\(name) could not be started: \(error.localizedDescription)", sessionEnded: true)
            finish(.ended, process: nil)
            throw failure
        }
        let closedMeanwhile = state.withLock { state in
            if state.phase == .starting { state.process = process }
            return state.phase != .starting
        }
        guard !closedMeanwhile else {
            process.terminate()
            throw AgentFailure(message: "\(name) was closed before it started.", sessionEnded: true)
        }

        command.started?(process.pid)

        Task.detached { [weak self] in
            while let line = await process.nextLine() {
                guard let self else { return }
                // Before anything else sees it: what the agent says is shown, saved and recorded.
                let line = self.command.key?.removed(from: line) ?? line
                self.traffic?.note(.agent, line)
                self.tell { $0.receive(line) }
            }
            self?.processEnded(process)
        }
        tell { $0.open() }

        let timeLimit = Task { [weak self, name, startTimeLimit] in
            try await Task.sleep(for: startTimeLimit)
            let seconds = Int(startTimeLimit.components.seconds)
            self?.settleStart(.failed(AgentFailure(message: "\(name) did not start within \(seconds) seconds.", sessionEnded: true)))
        }
        let outcome = await withCheckedContinuation { (waiter: CheckedContinuation<WireStep.Start, Never>) in
            let known = state.withLock { state in
                if state.started == nil { state.startWaiter = waiter }
                return state.started
            }
            if let known { waiter.resume(returning: known) }
        }
        timeLimit.cancel()
        if case .failed(let failure) = outcome {
            finish(.ended, process: process)
            throw failure
        }
    }

    func send(_ prompt: String) async throws {
        try state.withLock { state in
            switch state.phase {
            case .ready: break
            case .new, .starting: throw AgentFailure(message: "\(name) has not started yet.")
            case .closed, .ended: throw AgentFailure(message: "\(name) is no longer running.", sessionEnded: true)
            }
            guard !state.wire.turnIsRunning else { throw AgentFailure(message: "\(name) is still working on the last prompt.") }
            _ = carryOut(state.wire.prompt(prompt), &state)
        }
    }

    func answer(_ permissionID: String, with answer: PermissionAnswer) async {
        tell { $0.answer(permissionID, with: answer) }
    }

    func cancel() async {
        tell { $0.cancel() }
    }

    func close() async {
        let (process, busy, waiter) = state.withLock { state in
            guard state.phase != .closed else { return (AgentProcess?.none, false, CheckedContinuation<WireStep.Start, Never>?.none) }
            let busy = state.wire.turnIsRunning
            if state.phase != .ended { state.phase = .closed }
            let waiter = state.startWaiter
            state.startWaiter = nil
            if state.started == nil { state.started = .failed(AgentFailure(message: "\(name) was closed before it started.", sessionEnded: true)) }
            return (state.process, busy, waiter)
        }
        if let waiter, let started = state.withLock({ $0.started }) { waiter.resume(returning: started) }
        if let process, process.exit == nil {
            // After anything still to be written. An agent leaves when its input ends, but one
            // in the middle of a turn finishes the turn first, so that one is stopped outright.
            writer.async { process.closeInput() }
            var gone = false
            if !busy { gone = await process.waitForExit(upTo: Self.closingGrace) }
            if !gone {
                process.terminate()
                _ = await process.waitForExit(upTo: Self.closingGrace)
            }
        }
        continuation.finish()
        command.cleanUp()
    }

    // MARK: inside

    /// Tells the wire something and carries out what follows. Nothing once the session is over.
    private func tell(_ something: (inout any AgentWire) -> WireStep) {
        let settled = state.withLock { state -> (CheckedContinuation<WireStep.Start, Never>, WireStep.Start)? in
            guard state.phase == .starting || state.phase == .ready else { return nil }
            return carryOut(something(&state.wire), &state)
        }
        if let (waiter, start) = settled { waiter.resume(returning: start) }
    }

    /// Sends a step's events on, queues its lines for the agent, and notes how starting went.
    /// Returns whoever was waiting to hear about the start, to be told outside the lock.
    private func carryOut(_ step: WireStep, _ state: inout State) -> (CheckedContinuation<WireStep.Start, Never>, WireStep.Start)? {
        for event in step.events { continuation.yield(event) }
        if let process = state.process {
            for message in step.messages {
                guard let message = try? message.data() else { continue }
                let line = message + [0x0A]
                traffic?.note(.app, command.key?.removed(from: message) ?? message)
                writer.async { process.write(line) }
            }
        }
        guard let start = step.start, state.started == nil else { return nil }
        state.started = start
        if start == .ready, state.phase == .starting { state.phase = .ready }
        defer { state.startWaiter = nil }
        return state.startWaiter.map { ($0, start) }
    }

    private func settleStart(_ outcome: WireStep.Start) {
        let waiter = state.withLock { state -> CheckedContinuation<WireStep.Start, Never>? in
            guard state.started == nil else { return nil }
            state.started = outcome
            defer { state.startWaiter = nil }
            return state.startWaiter
        }
        waiter?.resume(returning: outcome)
    }

    /// The process is gone and everything it wrote has been read.
    private func processEnded(_ process: AgentProcess) {
        let message = stoppedMessage(process)
        traffic?.end(status: process.exit?.status, signal: process.exit?.signal, errorTail: lastWords(of: process))
        let waiter = state.withLock { state -> CheckedContinuation<WireStep.Start, Never>? in
            // Closed by the app: however it left, it is not a failure. Claude leaves with status 1
            // when its last turn was cancelled.
            guard state.phase == .starting || state.phase == .ready else { return nil }
            if state.phase == .ready {
                for event in state.wire.processEnded(message).events { continuation.yield(event) }
            }
            state.phase = .ended
            guard state.started == nil else { return nil }
            // While starting, the failure is what `start` throws, so it is not an event as well.
            state.started = .failed(AgentFailure(message: message, sessionEnded: true))
            defer { state.startWaiter = nil }
            return state.startWaiter
        }
        if let waiter, let started = state.withLock({ $0.started }) { waiter.resume(returning: started) }
        continuation.finish()
        command.cleanUp()
    }

    private func finish(_ phase: Phase, process: AgentProcess?) {
        state.withLock { $0.phase = phase }
        process?.terminate()
        continuation.finish()
        command.cleanUp()
    }

    private func lastWords(of process: AgentProcess) -> String {
        command.key?.removed(from: process.errorTail) ?? process.errorTail
    }

    /// Why the agent stopped, in its own last words where it left any.
    private func stoppedMessage(_ process: AgentProcess) -> String {
        let said = lastWords(of: process).split(separator: "\n").last.map(String.init) ?? ""
        if !said.isEmpty {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let shown = FolderPaths(command.workingFolder).shortened(said).replacing(home, with: "~")
            return "\(name) stopped unexpectedly: \(shown.prefix(300))"
        }
        switch process.exit {
        case .some(let exit) where exit.signal != nil: return "\(name) stopped unexpectedly (signal \(exit.signal!))."
        case .some(let exit): return "\(name) stopped unexpectedly (exit status \(exit.status ?? 0))."
        case nil: return "\(name) stopped unexpectedly."
        }
    }
}
