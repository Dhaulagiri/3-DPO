import Core
import DesignDocument
import Foundation

/// An agent that has been started for this design.
struct RunningAgent {
    var session: any AgentSession
    var kind: AgentKind
    /// The model it was asked to use, or `nil` for its default.
    var model: String?
    var effort: AgentEffort?
    /// It has no memory of this design: a conversation that is starting, not one picked up
    /// again. Its first prompt says what it cannot know.
    var isNew: Bool
    /// The notes on past prints it was last given. See `Session+PrintNotes`.
    var printNotesTold: [PrintNote] = []
}

/// The turn in progress.
struct Turn {
    /// Tells this turn from the next one, for what is decided about it later.
    var id = UUID()
    var prompt: String
    var agent: AgentKind
    var planFirst: Bool
    /// What was asked, if pins went with it.
    var pinned: Prompt?
    /// Of the job that readies the design for the turn, which was added when the prompt was sent.
    var ticket: SerialWork.Ticket
    /// The assistant's message that text is being added to.
    var streaming: TranscriptItem?
    /// Stop was asked for before the agent had the prompt.
    var stopAsked = false
    /// The agent's part is over and the app is recording the result.
    var isEnding = false
}

extension Session {
    // MARK: DesignActions

    public func send(_ prompt: Prompt) {
        guard let text = prompt.request, !state.isTurnRunning, !isClosed else { return }
        commitTweakNow()
        if package.history.isEmpty, !package.transcript.contains(where: \.isFromUser), let title = Words.title(from: prompt.text) {
            onTitleSuggested?(title)
        }
        // A face that no longer exists is not described to the agent as if it did.
        let selection = state.selection.flatMap { $0.face != nil || $0.reference.signature.isPoint ? $0.reference : nil }
        let pinned = prompt.pins.isEmpty ? nil : PinnedRequest(iteration: state.previewing ?? iterationOfPart, pins: prompt.pins.map { SentPin($0) })
        let item = log(.user(text: text, selection: selection?.label, attachments: prompt.attachments.map(\.lastPathComponent)), pinned: pinned)
        if pinned != nil, state.previewing != nil {
            state.returnedPrompt = ReturnedPrompt(prompt)
            return fail(PinProblem.onEarlierIteration.localizedDescription, status: "The request was not sent")
        }
        // Behind whatever the design was doing, a parameter change included.
        let ready = work.add { [self] _ in
            await prepare()
            endPreview()
            // A value that did not build was never written, and the agent is about to write the code.
            state.pendingValues = [:]
            state.failedValue = nil
            return await describePins(of: prompt, in: item)
        }
        turn = Turn(prompt: text, agent: state.agent, planFirst: prompt.planFirst, pinned: prompt.pins.isEmpty ? nil : prompt, ticket: ready.ticket)
        state.isTurnRunning = true
        state.turnClock = WorkClock(startingAt: environment.now())
        state.planIsWaiting = false
        record.planIsWaiting = false
        state.rejectedModel = nil
        state.activity = Activity(.agentWorking, "Starting \(state.agent.displayName)…")
        Task { await begin(text, selection: selection, prompt: prompt, after: ready) }
    }

    public func stop() {
        guard state.isTurnRunning, let turn, !turn.isEnding else { return }
        state.activity = Activity(.agentWorking, "Stopping…")
        self.turn?.stopAsked = true
        slicing?.cancel()
        if let agent { Task { await agent.session.cancel() } }
        guard !turn.stopAsked else { return }
        // Stopping is the agent's to do, and its answer is what ends the turn. One that never
        // answers would leave the window working for good, with nothing more to press.
        Task { [weak self, wait = environment.stopWait, id = turn.id] in
            try? await Task.sleep(for: wait)
            await self?.endTurnTheAgentLeftRunning(id)
        }
    }

    /// Closes an agent that was asked to stop and did not, and ends its turn as a stopped one. The
    /// conversation is the agent's own, so the next request picks it up again.
    private func endTurnTheAgentLeftRunning(_ id: UUID) async {
        guard let turn, turn.id == id, !turn.isEnding, let agent else { return }
        // From here on nothing it says is heard.
        self.agent = nil
        log(.note(Words.didNotStop(agent.kind)))
        // Gone before the turn is recorded, so that it writes nothing more to the design.
        await agent.session.close()
        guard self.turn?.id == id else { return }
        turnEnded(.cancelled)
    }

    public func answer(permission id: String, with answer: PermissionAnswer) {
        guard let agent, setPermission(id, to: answer == .allow ? .allowed : .denied) else { return }
        state.activity = Activity(.agentWorking, "\(agent.kind.displayName) is working…")
        Task { await agent.session.answer(id, with: answer) }
    }

    public func selectAgent(_ agent: AgentKind) {
        guard !state.isTurnRunning, agent != state.agent else { return }
        if state.planIsWaiting {
            // The other agent has not seen it, so it could not go ahead with it.
            state.planIsWaiting = false
            record.planIsWaiting = false
            log(.note("\(state.agent.displayName)’s plan was set aside, because \(agent.displayName) has not seen it."))
        }
        state.agent = agent
        state.agentModel = nil
        state.chosenModel = record.models[agent]
        state.rejectedModel = nil
        record.agent = agent
    }

    public func selectModel(_ model: String?) {
        guard !state.isTurnRunning, model != state.chosenModel else { return }
        record.models[state.agent] = model
        state.chosenModel = model
        state.rejectedModel = nil
        // What the window says is at work, until the agent says it again.
        state.agentModel = nil
    }

    // MARK: starting a turn

    /// - Parameter ready: The job that made the design ready and described the request's pins.
    private func begin(_ text: String, selection: FaceReference?, prompt: Prompt, after ready: SerialWork.Job<Result<String?, any Error>>) async {
        guard let pins = await ready.value, let turn, isPrepared else { return abandonTurn() }
        guard !turn.stopAsked else { return turnEnded(.cancelled) }
        let pinText: String?
        switch pins {
        case .success(let text): pinText = text
        case .failure(let error):
            fail(error.localizedDescription, status: "The request was not sent")
            state.returnedPrompt = ReturnedPrompt(prompt)
            return abandonTurn()
        }
        do {
            let agent = try await agentSession(for: turn.agent)
            guard !isCalledOff else { throw CancellationError() }
            tellAgentFilaments()
            let notes = record.notesForAgent
            let pastPrints = printer.map(environment.printNotes) ?? []
            let message = compose(text, selection: selection, pins: pinText, attachments: folder.attach(prompt.attachments), notes: notes, pastPrints: pastPrints, to: agent, planFirst: turn.planFirst)
            try await agent.session.send(message)
            self.agent?.isNew = false
            self.agent?.printNotesTold = pastPrints
            record.notesForAgent.removeAll { notes.contains($0) }
            if self.turn?.stopAsked == true { await agent.session.cancel() }
        } catch {
            // An agent that did not start because it was no longer wanted is not a failure.
            if isClosed { return abandonTurn() }
            if self.turn?.stopAsked == true { return turnEnded(.cancelled) }
            let reason = (error as? AgentFailure)?.message ?? error.localizedDescription
            state.rejectedModel = (error as? AgentFailure)?.rejectedModel
            fail(reason, status: "\(turn.agent.displayName) could not start")
            if !prompt.pins.isEmpty { state.returnedPrompt = ReturnedPrompt(prompt) }
            abandonTurn()
        }
    }

    /// The prompt is not to be sent any more: the design was closed or the turn stopped while
    /// the agent was being made ready.
    var isCalledOff: Bool { isClosed || turn?.stopAsked == true }

    /// Ends a turn whose result is not recorded: the agent never took it, which has been said
    /// already, or the design was closed.
    func abandonTurn() {
        turn = nil
        state.isTurnRunning = false
        state.turnClock = nil
        if state.activity.phase != .failed { rest() }
    }

    /// The session for an agent: the one that is running, or a new one that picks up the
    /// conversation this design had with that agent before. Another model or effort means a new one
    /// too: agents take these for a conversation they pick up again, and carry on with it.
    private func agentSession(for kind: AgentKind) async throws -> RunningAgent {
        if let agent, agent.kind == kind {
            if agent.model == record.models[kind], agent.effort == effort(for: kind) { return agent }
            self.agent = nil
            await agent.session.close()
        }
        if let other = agent {
            agent = nil
            await other.session.close()
            log(.note("Switched to \(kind.displayName). It starts a conversation of its own and reads the design as it is now."))
        }
        guard let resume = record.agentSessions[kind] else { return try await startAgent(kind, resuming: nil) }
        do {
            return try await startAgent(kind, resuming: resume)
        } catch where !isCalledOff {
            // The agent no longer has that conversation, or cannot start at all. Starting afresh
            // settles which: the second failure is the one to report.
            // A model it cannot use is no reason to give the conversation up.
            if (error as? AgentFailure)?.rejectedModel != nil { throw error }
            record.agentSessions[kind] = nil
            let agent: RunningAgent
            do { agent = try await startAgent(kind, resuming: nil) } catch {
                record.agentSessions[kind] = resume
                throw error
            }
            log(.note("\(kind.displayName) could not pick up the earlier conversation, so it starts a new one."))
            return agent
        }
    }

    private func effort(for kind: AgentKind) -> AgentEffort? { kind == .claude ? environment.effort() : nil }

    private func startAgent(_ kind: AgentKind, resuming resume: String?) async throws -> RunningAgent {
        guard !isCalledOff else { throw CancellationError() }
        let model = record.models[kind], effort = effort(for: kind)
        let launch = AgentLaunch(
            kind: kind, workingFolder: folder.url, resumeSessionID: resume, model: model,
            returnsToDefaultModel: resume != nil && model == nil && record.sessionModels[kind] != nil, effort: effort,
            toolRelay: toolServer?.command,
            agentStarted: { [weak toolServer] in toolServer?.answer(onlyAgent: $0) }, tools: tools)
        let session = try environment.agents.makeSession(launch)
        // Set before starting: Codex says which session it is while it starts.
        let running = RunningAgent(session: session, kind: kind, model: model, effort: effort, isNew: resume == nil)
        agent = running
        Task { [weak self] in
            for await event in session.events { self?.handle(event, from: session) }
            self?.streamEnded(session)
        }
        do {
            try await session.start()
            // `close` ended the agent it found, and nothing else will end one that has started since.
            if isClosed { throw CancellationError() }
        } catch {
            if agent?.session === session { agent = nil }
            await session.close()
            throw error
        }
        record.sessionModels[kind] = model
        return running
    }

    private func compose(
        _ text: String, selection: FaceReference?, pins: String?, attachments: [AttachedFile], notes: [String], pastPrints: [PrintNote],
        to agent: RunningAgent, planFirst: Bool
    ) -> String {
        var parts = [text]
        if let selection {
            parts.append("Selected face (the user clicked it in the 3D view; “this” refers to it):\n\(selection.description)")
        }
        if let pins { parts.append(pins) }
        if let attached = Attachments.text(attachments, for: agent.kind) { parts.append(attached) }
        var notes = notes
        if agent.isNew, package.head != nil {
            notes.insert("This design already has a part. Read \(folder.design.script.path.replacing(folder.url.path + "/", with: "")) as it is now before you change anything.", at: 0)
        }
        if !notes.isEmpty { parts.append("Since your last turn, in the app: " + notes.joined(separator: " ")) }
        if let pastPrints = AgentText.printNotes(pastPrints, told: agent.printNotesTold) { parts.append(pastPrints) }
        if planFirst {
            parts.append("Plan first: say what you would do and how, and change nothing yet. Do not edit the design or call the build tool until the user tells you to go ahead.")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: what the agent does

    private func handle(_ event: AgentEvent, from session: any AgentSession) {
        guard let agent, agent.session === session else { return }
        let name = agent.kind.displayName
        switch event {
        case .sessionStarted(let id, let model):
            if !model.isEmpty { state.agentModel = model }
            if record.agentSessions[agent.kind] != id { record.agentSessions[agent.kind] = id }
        case .textDelta(let text), .message(let text):
            guard turn != nil else { return }
            append(text)
            state.activity = Activity(.agentWorking, "\(name) is writing…")
        case .thinking:
            guard turn != nil else { return }
            state.activity = Activity(.agentWorking, "\(name) is thinking…")
        case .toolStarted(let id, let tool, let input):
            guard turn != nil else { return }
            turn?.streaming = nil
            let words = Words.tool(tool, input)
            log(.activity(ToolActivity(toolID: id, tool: tool, running: words.running, done: words.done)))
            state.activity = Activity(.agentWorking, "\(words.running)…")
        case .toolFinished(let id, let ok, let detail):
            // Of a tool the user stopped, an agent says what it was told, which is not a reason.
            setTool(id, to: ok ? .ok : .failed, because: ok || turn?.stopAsked == true ? nil : Words.reason(detail))
        case .permission(let request):
            guard turn != nil else { return }
            turn?.streaming = nil
            let words = Words.permission(request.tool, request.input, summary: request.summary)
            log(.permission(PermissionCard(
                id: request.id, tool: request.tool, summary: Words.shortened(request.summary),
                headline: words.headline, reason: words.reason, note: words.note)))
            state.turnClock?.pause(at: environment.now())
            state.activity = Activity(.waitingForUser, "\(name) is waiting for you")
        case .permissionWithdrawn(let id):
            setPermission(id, to: .withdrawn)
        case .turnFinished(let result):
            turnEnded(result.status)
        case .modelSwitched(let asked, let answered):
            log(.note("\(name) had \(AgentKind.shownModel(answered)) answer this request in place of \(AgentKind.shownModel(asked))."))
        case .error(let failure):
            turn?.streaming = nil
            if let model = failure.rejectedModel {
                state.rejectedModel = model
                // Nobody answered it, so its pins are not lost.
                if let pinned = turn?.pinned { state.returnedPrompt = ReturnedPrompt(pinned) }
            }
            log(.error(Words.shortened(failure.message)))
            if failure.sessionEnded { agentIsGone(session) }
        }
    }

    /// The end of the stream is the end of the session, and of any turn that was running.
    private func streamEnded(_ session: any AgentSession) {
        guard let agent, agent.session === session else { return }
        agentIsGone(session)
    }

    private func agentIsGone(_ session: any AgentSession) {
        guard let agent, agent.session === session else { return }
        self.agent = nil
        Task { await session.close() }
        turnEnded(.failed)
    }

    private func append(_ text: String) {
        if var item = turn?.streaming, case .assistant(let before) = item.kind {
            // Shortened as a whole: a path may arrive in two pieces.
            item.kind = .assistant(text: Words.shortened(before + text))
            turn?.streaming = item
            package.update(item)
        } else {
            // A new message starts without the blank line that set it apart from the last one.
            let start = String(text.drop(while: \.isWhitespace))
            guard !start.isEmpty else { return }
            turn?.streaming = log(.assistant(text: Words.shortened(start)))
        }
    }

    private func setTool(_ id: String, to state: ToolActivity.State, because reason: String? = nil) {
        for var item in package.transcript.reversed() {
            guard case .activity(var activity) = item.kind, activity.toolID == id, activity.state == .running else { continue }
            activity.state = state
            activity.reason = reason
            item.kind = .activity(activity)
            package.update(item)
            return
        }
    }

    /// Says whether there was such a request still waiting.
    @discardableResult
    private func setPermission(_ id: String, to state: PermissionCard.State) -> Bool {
        for var item in package.transcript.reversed() {
            guard case .permission(var card) = item.kind, card.id == id, card.state == .pending else { continue }
            card.state = state
            item.kind = .permission(card)
            package.update(item)
            if !package.transcript.contains(where: \.isPendingPermission) { self.state.turnClock?.resume(at: environment.now()) }
            return true
        }
        return false
    }

    // MARK: ending a turn

    private func turnEnded(_ status: TurnStatus) {
        guard let turn, !turn.isEnding else { return }
        self.turn?.isEnding = true
        self.turn?.streaming = nil
        // Whatever was still open ends with the turn, whether or not the agent said so.
        for item in package.transcript {
            switch item.kind {
            case .activity(let activity) where activity.state == .running: setTool(activity.toolID, to: .failed)
            case .permission(let card) where card.state == .pending: setPermission(card.id, to: .withdrawn)
            default: break
            }
        }
        if status == .cancelled { log(.note("Stopped.")) }
        // A build or slice the agent asked for may still be running. The agent is not waiting for it.
        slicing?.cancel()
        work.add { [self] _ in await finishTurn(turn, status) }
    }

    /// Brings what the agent left in the working folder into the document. A turn that changed
    /// the code becomes one iteration; one that only asked or answered a question becomes none.
    private func finishTurn(_ turn: Turn, _ status: TurnStatus) async {
        keepOutlines(ticket: turn.ticket)
        keepFitTestScript(ticket: turn.ticket)
        let code = folder.code() ?? package.code
        var changed = code != package.code
        if changed, turn.ticket.isCurrent {
            record.tweaked = false
            if !isBuilt(code) { await build(renderPreview: false) }
            changed = await recordIteration(kind: .agent, agent: turn.agent, summary: turn.prompt, ticket: turn.ticket)
        } else if changed || (built != nil && !isBuilt(code)) {
            // It tried something, or wrote among the generated files, and put the code back. Or the
            // user went back to an old version of the file meanwhile, and what it left is dropped.
            changed = false
            await adoptHead(tellingAgent: false)
        } else {
            // It may have written among the pieces, which are sliced from there.
            await cutIntoPieces()
        }
        if turn.planFirst, status == .completed, !changed {
            state.planIsWaiting = true
            record.planIsWaiting = true
        }
        keepTimeWorked()
        self.turn = nil
        state.isTurnRunning = false
        // Unchanged, it is sliced already, unless only its figures were known.
        startSlice()
    }

    /// Puts how long the turn took on its last entry, so that it is saved with the conversation.
    private func keepTimeWorked() {
        if let clock = state.turnClock, var last = package.transcript.last {
            last.worked = clock.worked(at: environment.now())
            package.update(last)
        }
        state.turnClock = nil
    }

    /// Whether the last build was of this code and what it exported is still as it left it. The
    /// slicer reads those files, and an agent can write them.
    private func isBuilt(_ code: String) -> Bool {
        guard let built, built.hash == WorkingFolder.hash(code) else { return false }
        return built.report == nil || built.exported == folder.exportedHash()
    }
}

extension TranscriptItem {
    var isFromUser: Bool { if case .user = kind { true } else { false } }
    var isPendingPermission: Bool { if case .permission(let card) = kind { card.state == .pending } else { false } }
}
