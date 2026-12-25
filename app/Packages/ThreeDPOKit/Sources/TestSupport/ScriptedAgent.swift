import Core
import Foundation
import Synchronization

/// An agent session that plays a `ScriptedSession` back: no process, no network, no agent.
///
/// Each prompt plays the next turn of the script, whatever the prompt says. The events come out
/// in order; a `write` step puts the recorded file into the working folder first, and a `tool`
/// step calls `AgentLaunch.tools`, as a live agent's call would arrive through the relay. What a
/// tool returns does not change the events that follow: those are the recording's.
///
/// At an `awaitPermission` step the turn waits for `answer`, and at an `awaitCancel` step for
/// `cancel`, then carries on with what the agent did next in the recording. A cancel that comes
/// early is kept for the `awaitCancel` ahead. A cancel in a turn that was not cancelled when
/// recorded stops the turn where it is, the way the adapters end one: tools still running are
/// finished as stopped, a request still waiting is withdrawn, and the turn ends as cancelled.
public actor ScriptedAgent: AgentSession {
    /// Something playback did or noticed, for a test to look at afterwards.
    public enum Note: Equatable, Sendable {
        /// What the test sent for a turn. The script's own prompt is in `script.turns`.
        case prompt(String)
        /// A tool was called, with what it returned. `nil` where there is no handler, or the call
        /// was left running because the recording's turn was cancelled during it.
        case tool(String, ToolResult?)
        case answer(id: String, PermissionAnswer, recorded: PermissionAnswer?)
        /// A `write` step whose file could not be put in the working folder.
        case couldNotWrite(String)
    }

    public nonisolated let events: AsyncStream<AgentEvent>
    public nonisolated let script: ScriptedSession
    public nonisolated let launch: AgentLaunch
    public private(set) var notes: [Note] = []

    private nonisolated let continuation: AsyncStream<AgentEvent>.Continuation
    private let answersItself: Bool
    private let pace: Duration

    private var started = false
    private var closed = false
    private var nextTurn = 0
    private var playing: Task<Void, Never>?
    /// The steps of the running turn that are still to come.
    private var remaining: ArraySlice<ScriptedSession.Step> = []
    private var answers: [String: PermissionAnswer] = [:]
    private var permissionWaiter: (id: String, waiter: CheckedContinuation<Void, Never>)?
    private var cancelWaiter: CheckedContinuation<Void, Never>?
    /// A cancel has been asked for and the `awaitCancel` it belongs to is still ahead.
    private var cancelAsked = false
    /// Cancelled where the recording was not: the turn stops here.
    private var stopped = false
    private var openTools: [String] = []
    private var openRequests: [String] = []
    private var calls: [Task<ToolResult?, Never>] = []

    /// - Parameters:
    ///   - answersItself: Give the recorded answers and cancel where the recording was cancelled,
    ///     without waiting to be told: for a test or a preview that only wants the events.
    ///   - pace: A pause after each step, for watching a session play.
    public init(_ script: ScriptedSession, launch: AgentLaunch, answersItself: Bool = false, pace: Duration = .zero) {
        self.script = script
        self.launch = launch
        self.answersItself = answersItself
        self.pace = pace
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
    }

    /// Whether a turn is playing.
    public var isBusy: Bool { playing != nil }
    /// How many of the script's turns have been started.
    public var turnsPlayed: Int { nextTurn }

    // MARK: AgentSession

    public func start() throws {
        guard !closed else { throw AgentFailure(message: "The scripted agent is no longer running.", sessionEnded: true) }
        guard !started else { throw AgentFailure(message: "The scripted agent has already been started.") }
        started = true
    }

    public func send(_ prompt: String) throws {
        guard !closed else { throw AgentFailure(message: "The scripted agent is no longer running.", sessionEnded: true) }
        guard started else { throw AgentFailure(message: "The scripted agent has not started yet.") }
        guard playing == nil else { throw AgentFailure(message: "The scripted agent is still working on the last prompt.") }
        guard nextTurn < script.turns.count else {
            throw AgentFailure(message: "The scripted session has \(script.turns.count) turns and was sent another prompt.")
        }
        notes.append(.prompt(prompt))
        remaining = script.turns[nextTurn].steps[...]
        nextTurn += 1
        (cancelAsked, stopped) = (false, false)
        playing = Task { await self.play() }
    }

    public func answer(_ permissionID: String, with answer: PermissionAnswer) {
        guard openRequests.contains(permissionID), answers[permissionID] == nil else { return }
        answers[permissionID] = answer
        openRequests.removeAll { $0 == permissionID }
        if let waiting = permissionWaiter, waiting.id == permissionID {
            permissionWaiter = nil
            waiting.waiter.resume()
        }
    }

    public func cancel() {
        guard playing != nil, !stopped else { return }
        if let waiter = cancelWaiter {
            cancelWaiter = nil
            waiter.resume()
        } else if remaining.contains(.awaitCancel) {
            cancelAsked = true
        } else {
            stopped = true
            wake()
        }
    }

    public func close() {
        guard !closed else { return }
        closed = true
        wake()
        continuation.finish()
    }

    // MARK: playing

    private func play() async {
        while let step = remaining.popFirst(), !closed, !stopped {
            switch step {
            case .event(let event):
                emit(event)
            case .write(let write):
                do {
                    let file = launch.workingFolder.appending(path: write.path)
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try script.content(of: write).write(to: file, options: .atomic)
                } catch {
                    notes.append(.couldNotWrite(write.path))
                }
            case .tool(let call):
                await run(call)
            case .awaitPermission(let id, let recorded):
                if answersItself, let recorded { answer(id, with: recorded) }
                if answers[id] == nil {
                    await withCheckedContinuation { permissionWaiter = (id, $0) }
                }
                if let given = answers[id] { notes.append(.answer(id: id, given, recorded: recorded)) }
            case .awaitCancel:
                if !cancelAsked, !answersItself {
                    await withCheckedContinuation { cancelWaiter = $0 }
                }
                cancelAsked = false
                // The call that was running when the recording was cancelled is told to stop and
                // not waited for: a live agent's turn ends without it too.
                calls.forEach { $0.cancel() }
                calls = []
            }
            if pace > .zero, !closed, !stopped { try? await Task.sleep(for: pace) }
        }
        calls.forEach { $0.cancel() }
        calls = []
        if stopped, !closed {
            for tool in openTools { continuation.yield(.toolFinished(id: tool, ok: false, detail: "Stopped.")) }
            for request in openRequests { continuation.yield(.permissionWithdrawn(id: request)) }
            continuation.yield(.turnFinished(TurnResult(status: .cancelled)))
        }
        (openTools, openRequests, answers, remaining) = ([], [], [:], [])
        playing = nil
    }

    private func run(_ call: ScriptedSession.ToolCall) async {
        guard let tools = launch.tools else {
            notes.append(.tool(call.name, nil))
            return
        }
        let running = Task<ToolResult?, Never> { await tools.call(tool: call.name, arguments: call.arguments) }
        calls.append(running)
        if call.interrupted == true {
            notes.append(.tool(call.name, nil))
        } else {
            let result = await running.value
            calls.removeAll { $0 == running }
            notes.append(.tool(call.name, result))
        }
    }

    private func emit(_ event: AgentEvent) {
        switch event {
        case .toolStarted(let id, _, _): openTools.append(id)
        case .toolFinished(let id, _, _): openTools.removeAll { $0 == id }
        case .permission(let request): openRequests.append(request.id)
        case .permissionWithdrawn(let id): openRequests.removeAll { $0 == id }
        default: break
        }
        continuation.yield(event)
    }

    /// Lets a turn that is waiting, or in a tool call, carry on to where it notices it is over.
    private func wake() {
        permissionWaiter?.waiter.resume()
        permissionWaiter = nil
        cancelWaiter?.resume()
        cancelWaiter = nil
        calls.forEach { $0.cancel() }
    }
}

/// Makes scripted agents. Each new session plays the next script that was recorded with the agent
/// asked for, so a test that restarts a session, or changes agent, gives one script for each.
public final class ScriptedAgentLauncher: AgentLauncher {
    private struct State {
        var waiting: [ScriptedSession]
        var launches: [AgentLaunch] = []
        var sessions: [ScriptedAgent] = []
        var models: [AgentKind: [AgentModel]] = [:]
    }

    private let state: Mutex<State>
    private let answersItself: Bool
    private let pace: Duration

    public init(_ scripts: [ScriptedSession], answersItself: Bool = false, pace: Duration = .zero) {
        state = Mutex(State(waiting: scripts))
        self.answersItself = answersItself
        self.pace = pace
    }

    /// A launcher for the fixtures with these names under `Fixtures/sessions`.
    public convenience init(fixtures names: String..., answersItself: Bool = false, pace: Duration = .zero) throws {
        try self.init(names.map(Fixtures.scriptedSession), answersItself: answersItself, pace: pace)
    }

    /// What each session was asked to start with, in order: the working folder, the session to
    /// pick up, the tools.
    public var launches: [AgentLaunch] { state.withLock { $0.launches } }
    /// The sessions made so far, in order.
    public var sessions: [ScriptedAgent] { state.withLock { $0.sessions } }

    /// What the agents say they can work with.
    public func offer(_ models: [AgentModel], for agent: AgentKind) { state.withLock { $0.models[agent] = models } }
    public func models(of agent: AgentKind) async throws -> [AgentModel] { state.withLock { $0.models[agent] ?? [] } }

    public func makeSession(_ launch: AgentLaunch) throws -> any AgentSession {
        try state.withLock { state in
            guard let next = state.waiting.firstIndex(where: { $0.manifest.agent == launch.kind }) else {
                throw AgentFailure(message: "No scripted session is left for \(launch.kind.displayName).", sessionEnded: true)
            }
            let session = ScriptedAgent(state.waiting.remove(at: next), launch: launch, answersItself: answersItself, pace: pace)
            state.launches.append(launch)
            state.sessions.append(session)
            return session
        }
    }
}
