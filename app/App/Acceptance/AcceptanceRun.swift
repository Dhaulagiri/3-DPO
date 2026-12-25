import AppKit
import AppUI
import Core

/// Carries out the milestone run of docs/architecture.md in this launch, and writes down what
/// happened. `scripts/acceptance.sh` starts the app once for each phase with these set, makes the
/// model file, scores what was saved and writes the report:
///
///     THREEDPO_ACCEPTANCE              the report folder
///     THREEDPO_ACCEPTANCE_AGENT        claude or codex: the agent of every design it starts
///     THREEDPO_ACCEPTANCE_PHASE        new, reopened or model: see `Phase`
///     THREEDPO_ACCEPTANCE_EXAMPLE      for the example phase: the name of one of `StarterExample.all`
///     THREEDPO_ACCEPTANCE_TURN_LIMIT   how many seconds an agent's turn may take; 600 if left out
///
/// With the first one set the agents are live, unless `THREEDPO_REHEARSAL` or `THREEDPO_SCRIPTED`
/// is set too. No link is ever opened: `AppEnvironment` sees to that, and what was asked for is in
/// `links.txt` in the report folder.
///
/// Everything is done through the window: menu commands, the buttons and the prompt. Where no
/// control can be worked from inside the app (a file panel, a row of the list) the command that
/// control sends is sent instead, and `report.json` says so.
///
/// To add a step, add it to `steps`, and its words to `STEPS` in `scripts/acceptance/report.py`.
@MainActor
final class AcceptanceRun {
    /// One launch of the app each.
    enum Phase: String {
        /// Makes a design, changes it, saves it and quits.
        case new
        /// Opens that design again.
        case reopened
        /// Starts two more designs, each from a model file.
        case model
        /// On its own, instead of the others: sends one of the starter examples.
        case example
    }

    struct Request {
        static let variable = "THREEDPO_ACCEPTANCE"
        var folder: URL
        var agent: AgentKind
        var phase: Phase
        var turnLimit: Duration
        var example: StarterExample?

        private static func value(_ ending: String = "") -> String? {
            ProcessInfo.processInfo.environment[variable + ending].flatMap { $0.isEmpty ? nil : $0 }
        }

        static var isAsked: Bool { folder != nil }
        static var folder: URL? { value().map { URL(filePath: $0) } }

        /// `nil` if a variable is missing or says something else, and then nothing is run.
        static func read() -> Request? {
            guard let folder, let agent = value("_AGENT").flatMap(AgentKind.init), let phase = value("_PHASE").flatMap(Phase.init) else { return nil }
            let example = value("_EXAMPLE").flatMap { name in StarterExample.all.first { $0.name == name } }
            guard phase != .example || example != nil else { return nil }
            return Request(folder: folder, agent: agent, phase: phase, turnLimit: .seconds(value("_TURN_LIMIT").flatMap(Int.init) ?? 600), example: example)
        }
    }

    struct Step {
        /// Its number in docs/architecture.md.
        var number: Int
        var name: String
        var phase: Phase
        /// Does the step, puts what it saw in `evidence`, and returns what was not as it should
        /// be. Throws `CannotRun` if an earlier failure leaves nothing to do it with.
        var run: @MainActor (AcceptanceRun) async throws -> [String]
    }

    static let steps: [Step] = [
        Step(number: 1, name: "new-design", phase: .new) { try await $0.newDesign() },
        Step(number: 2, name: "stepper", phase: .new) { try await $0.stepper() },
        Step(number: 3, name: "ask-about-face", phase: .new) { try await $0.askAboutFace() },
        Step(number: 4, name: "go-back", phase: .new) { try await $0.goBack() },
        Step(number: 5, name: "undo-redo", phase: .new) { try await $0.undoAndRedo() },
        Step(number: 6, name: "reopen", phase: .reopened) { try await $0.reopen() },
        Step(number: 7, name: "print-file", phase: .reopened) { try await $0.printFile() },
        Step(number: 8, name: "model-file", phase: .model) { try await $0.modelFile() },
        Step(number: 9, name: "supports", phase: .model) { try await $0.supports() },
        Step(number: 1, name: "example", phase: .example) { try await $0.example() },
        Step(number: 2, name: "example-print-file", phase: .example) { try await $0.printFile() },
    ]

    struct CannotRun: Error { var reason: String }

    // MARK: starting

    private static var running: AcceptanceRun?

    /// True if this launch is for an acceptance run, whether or not it could be started.
    static func startIfAsked() -> Bool {
        guard Request.isAsked else { return false }
        guard let request = Request.read() else {
            FileHandle.standardError.write(Data("The acceptance run was asked for with a variable missing or misspelled. Nothing was started.\n".utf8))
            NSApp.terminate(nil)
            return true
        }
        let run = AcceptanceRun(request)
        running = run
        Task { await run.run() }
        return true
    }

    let request: Request
    private var report: [String: Any]
    /// What the step that is running saw.
    var evidence: [String: Any] = [:]
    var document: Document?
    lazy var watcher = TranscriptWatcher(run: self)

    private init(_ request: Request) {
        self.request = request
        report = ["phase": request.phase.rawValue, "agent": request.agent.rawValue, "finished": false, "steps": [Any]()]
    }

    private func run() async {
        // The Mac may be left alone while this runs, and must not slow the app down or sleep.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Acceptance run")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        precondition(AppEnvironment.shared.recordedLinks != nil, "an acceptance run must not be able to open a link")

        var done: [[String: Any]] = []
        for step in Self.steps where step.phase == request.phase {
            evidence = [:]
            var entry: [String: Any] = ["number": step.number, "name": step.name, "state": "started"]
            // Written first, so that the report can say which step the app went down in.
            save(done + [entry])
            let began = ContinuousClock.now
            do {
                let problems = try await step.run(self)
                entry["state"] = problems.isEmpty ? "passed" : "failed"
                entry["problems"] = problems
            } catch {
                entry["state"] = "notRun"
                entry["problems"] = [(error as? CannotRun)?.reason ?? error.localizedDescription]
            }
            entry["seconds"] = Self.seconds(since: began)
            await settle()
            await picture("\(step.number)-\(step.name)")
            entry["evidence"] = evidence
            done.append(entry)
            save(done)
        }
        await finish()
        report["finished"] = true
        save(done)
        NSApp.terminate(nil)
    }

    private func save(_ steps: [[String: Any]]) {
        report["steps"] = steps
        report["tools"] = watcher.tools
        report["permissions"] = watcher.permissions
        report["model"] = document?.session.state.agentModel ?? report["model"] ?? ""
        write(report, to: "phase-\(request.phase.rawValue).json")
    }

    func write(_ object: [String: Any], to name: String) {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try? data?.write(to: request.folder.appending(component: name), options: .atomic)
    }

    /// Ends the launch with nothing of the run left for the app to bring back or to ask about.
    private func finish() async {
        let name = switch request.phase {
        case .new, .reopened: "Tray"
        case .model: "Model with Supports"
        case .example: "Example"
        }
        await putAway(as: "\(name).3dpo")
    }

    /// Saves the design in the report folder, where the next phase finds the tray, and closes it.
    func putAway(as name: String) async {
        guard let document else { return }
        await settle()
        do {
            if document.fileURL == nil {
                try await document.save(to: request.folder.appending(component: name), ofType: Document.writableTypes[0], for: .saveAsOperation)
            } else {
                try await document.autosave(withImplicitCancellability: false)
            }
            report["saved"] = (report["saved"] as? [String] ?? []) + [name]
        } catch {
            report["saveError"] = error.localizedDescription
            document.updateChangeCount(.changeCleared)
        }
        // After the save, which names the design after its file.
        if request.phase == .new { write(Self.snapshot(of: document), to: "before-quitting.json") }
        report["model"] = document.session.state.agentModel ?? report["model"] ?? ""
        document.close()
        // The agent and the engine are given time to end by themselves.
        await document.session.close()
        self.document = nil
    }

    // MARK: what the steps share

    var driver: WindowDriver {
        get throws {
            guard let window = document?.windowControllers.first?.window else { throw CannotRun(reason: "There was no design window.") }
            return WindowDriver(window: window)
        }
    }

    func design() throws -> Document {
        guard let document else { throw CannotRun(reason: "There was no design to work on.") }
        return document
    }

    /// The design, if it has a part to do something with.
    func designWithPart() throws -> Document {
        let document = try design()
        guard document.session.state.hasPart else { throw CannotRun(reason: "There was no part to work on, because an earlier step did not make one.") }
        return document
    }

    /// Chooses New in the File menu, and the agent in the Agent menu.
    func newDocument() async throws {
        let before = NSDocumentController.shared.documents
        guard let item = WindowDriver.menuItem("New"), let action = item.action, NSApp.sendAction(action, to: nil, from: item) else {
            throw CannotRun(reason: "New in the File menu did nothing.")
        }
        await WindowDriver.wait(.seconds(20)) { NSDocumentController.shared.documents.count > before.count }
        guard let new = NSDocumentController.shared.documents.first(where: { !before.contains($0) }) as? Document else {
            throw CannotRun(reason: "New in the File menu made no design.")
        }
        try await adopt(new)
        try driver.choose(request.agent == .claude ? "Use Claude" : "Use Codex")
        guard new.session.state.agent == request.agent else { throw CannotRun(reason: "The agent could not be chosen in the Agent menu.") }
    }

    func adopt(_ document: Document) async throws {
        self.document = document
        guard await WindowDriver.wait(.seconds(20), for: { document.windowControllers.first?.window?.isVisible == true }) else {
            throw CannotRun(reason: "The design’s window did not appear.")
        }
        watcher.watch(document)
        await settle()
    }

    /// Waits for the builds and slices to end.
    @discardableResult
    func settle(_ limit: Duration = .seconds(180)) async -> Bool {
        guard let session = document?.session else { return true }
        return await WindowDriver.wait(limit) { !session.isBusy }
    }

    /// Writes the prompt in the window and presses Send, waits for the turn to end, and says how
    /// it went. A turn that takes too long is stopped with the Stop command.
    func turn(_ prompt: String) async throws -> (evidence: [String: Any], problems: [String]) {
        let document = try design(), state = document.session.state, driver = try driver
        let itemsBefore = state.transcript.count
        func hasBegun() -> Bool { state.transcript.count > itemsBefore }
        driver.choose("Conversation")
        guard await WindowDriver.wait(.seconds(10), for: { driver.type(prompt: prompt) }) else {
            throw CannotRun(reason: "The message could not be typed in the window.")
        }
        // The button takes a moment to notice the text. It sends once: sending empties the field.
        let began = ContinuousClock.now
        var route = "typed in the window and sent with its Send button"
        let sent = await WindowDriver.wait(.seconds(5), every: .milliseconds(200)) {
            if !hasBegun() { driver.press(identifier: "send") }
            return hasBegun()
        }
        if !sent {
            route = "typed in the window and sent with Send in the menu"
            driver.choose("Send")
            guard await WindowDriver.wait(.seconds(5), for: hasBegun) else { throw CannotRun(reason: "The message could not be sent.") }
        }
        var evidence: [String: Any] = ["prompt": prompt, "route": route], problems: [String] = []
        if await !WindowDriver.wait(request.turnLimit, for: { !state.isTurnRunning }) {
            driver.choose("Stop")
            let stopped = await WindowDriver.wait(.seconds(60)) { !state.isTurnRunning }
            evidence["stopped"] = true
            problems.append("The agent had not finished after \(request.turnLimit.components.seconds) seconds and was stopped" + (stopped ? "." : ", but it did not stop."))
        }
        evidence["seconds"] = Self.seconds(since: began)
        await settle()
        evidence["secondsWithSlicing"] = Self.seconds(since: began)
        let new = state.transcript.dropFirst(itemsBefore)
        evidence["reply"] = new.compactMap { if case .assistant(let text) = $0.kind { text } else { nil } }.joined(separator: "\n\n")
        let errors = new.compactMap { if case .error(let text) = $0.kind { text } else { nil } }
        evidence["errors"] = errors
        evidence["notes"] = new.compactMap { if case .note(let text) = $0.kind { text } else { nil } }
        evidence["promptsAdded"] = new.count { if case .user = $0.kind { true } else { false } }
        problems += errors.map { "The app reported an error: \($0)" }
        return (evidence, problems)
    }

    /// Notes the part as it is now, and says what is wrong with it.
    func part(_ state: DesignState, as name: String = "part") -> [String] {
        evidence[name] = Self.facts(state)
        guard state.hasPart else { return ["No part appeared."] }
        var problems: [String] = []
        if let error = state.buildError { problems.append("The part did not build: \(error)") }
        if state.checks.isEmpty { problems.append("No checks were run.") }
        problems += state.checks.filter { $0.status == .fail }.map { "A check failed: \($0.name), \($0.detail)" }
        if let figures = state.sliceSummary, state.sliceIsCurrent {
            if figures.seconds <= 0 || figures.grams <= 0 || figures.metres <= 0 { problems.append("The print figures were empty.") }
        } else {
            problems.append("The print time and filament did not appear.")
        }
        return problems
    }

    static func facts(_ state: DesignState) -> [String: Any] {
        var facts: [String: Any] = [
            "size": state.size ?? [], "checks": state.checks.map { ["name": $0.name, "status": $0.status.rawValue, "detail": $0.detail] },
            "iterations": state.iterations.map(\.kind.rawValue), "current": state.head.flatMap(state.number) ?? 0,
            "parameters": state.parameters.map(\.name), "status": state.activity.line(in: state.units),
        ]
        if let figures = state.sliceSummary {
            facts["figures"] = [
                "seconds": figures.seconds, "grams": figures.grams, "metres": figures.metres, "layers": figures.layers,
                "filaments": figures.filaments.map { ["name": $0.name, "colour": $0.colour ?? "", "grams": $0.grams, "purged": $0.wastedGrams ?? 0] as [String: Any] },
                "changes": figures.filamentChanges ?? 0, "purged": figures.wastedGrams ?? 0, "changeSeconds": figures.changeSeconds ?? 0,
                "warning": figures.warning, "areCurrent": state.sliceIsCurrent, "shown": figures.figures(in: state.units),
            ]
        }
        facts["bodies"] = state.bodies.map { ["label": $0.label, "colour": $0.colour ?? "", "slot": $0.slot] as [String: Any] }
        if let cost = state.colourCost {
            facts["estimate"] = ["changes": cost.changes, "minutes": cost.minutes, "grams": cost.grams, "pieces": cost.bodies.map { ["label": $0.label, "changes": $0.changes] as [String: Any] }] as [String: Any]
        }
        return facts
    }

    /// What must be the same after the design has been closed and opened again.
    static func snapshot(of document: Document) -> [String: Any] {
        let state = document.session.state, package = document.session.package
        return [
            "title": state.title,
            "iterations": state.iterations.map { "\($0.id.uuidString) \($0.kind.rawValue) \($0.codeHash) undone:\($0.undone) \($0.summary)" },
            "current": state.head?.uuidString ?? "",
            "conversation": state.transcript.map { "\($0.id.uuidString) \($0.kind)" },
            "code": package.code, "size": (state.size ?? []).map { ($0 * 1000).rounded() / 1000 },
            "triangles": state.mesh?.triangleCount ?? 0,
            "parameters": state.parameters.map { "\($0.name) \($0.value)" },
            "checks": state.checks.map { "\($0.name) \($0.status.rawValue)" },
            "figures": state.sliceSummary?.figures(in: state.units) ?? "",
            "agentConversation": document.session.record.agentSessions[document.session.state.agent] ?? "",
        ]
    }

    /// Puts the current part's files in the report folder, for the scorer.
    func keepPart(_ document: Document, as name: String) {
        guard let head = document.session.state.head else { return }
        for file in ["step", "stl"] {
            try? document.session.package.cachedFile("part.\(file)", of: head)?.write(to: request.folder.appending(component: "\(name).\(file)"))
        }
        try? document.session.package.code.write(to: request.folder.appending(component: "\(name).py"), atomically: true, encoding: .utf8)
    }

    func picture(_ name: String) async {
        guard let driver = try? driver else { return }
        do {
            guard let picture = try await driver.picture() else { return }
            try picture.write(to: request.folder.appending(component: "\(name).png"))
            evidence["pictures"] = (evidence["pictures"] as? [String] ?? []) + ["\(name).png"]
        } catch {
            evidence["pictureError"] = String(describing: error)
        }
    }

    static func seconds(since start: ContinuousClock.Instant) -> Double {
        ((ContinuousClock.now - start) / .milliseconds(1)).rounded() / 1000
    }
}

/// Follows a design's conversation while the run goes on: how long each tool call takes, and the
/// permission requests, which it answers as a careful person would. The app's own tools may be
/// used, and everything else is refused.
@MainActor
final class TranscriptWatcher {
    private unowned let run: AcceptanceRun
    private(set) var tools: [[String: Any]] = []
    private(set) var permissions: [[String: Any]] = []
    private var following: Task<Void, Never>?

    init(run: AcceptanceRun) { self.run = run }

    func watch(_ document: Document) {
        following?.cancel()
        // What a reopened design's conversation already holds is not of this launch.
        var seen = Set(document.session.state.transcript.map(\.id))
        following = Task { [weak self] in
            var open: [UUID: (at: Int, since: ContinuousClock.Instant)] = [:]
            while !Task.isCancelled {
                guard let self else { return }
                for item in document.session.state.transcript.suffix(200) {
                    switch item.kind {
                    case .activity(let activity):
                        if seen.insert(item.id).inserted {
                            open[item.id] = (self.tools.count, .now)
                            self.tools.append(["tool": activity.tool, "what": activity.done, "state": "running", "seconds": 0])
                        }
                        if let call = open[item.id] {
                            self.tools[call.at]["seconds"] = AcceptanceRun.seconds(since: call.since)
                            self.tools[call.at]["state"] = activity.state.rawValue
                            if let reason = activity.reason { self.tools[call.at]["reason"] = reason }
                            if activity.state != .running { open[item.id] = nil }
                        }
                    case .permission(let card):
                        if seen.insert(item.id).inserted { self.answer(card) }
                    default: break
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func answer(_ card: PermissionCard) {
        let isOwn = card.tool.hasPrefix("mcp__\(AgentTools.serverName)")
        let pressed = (try? run.driver.choose(isOwn ? "Allow Request" : "Deny Request")) ?? false
        permissions.append(["tool": card.tool, "what": card.summary, "answer": pressed ? (isOwn ? "allowed" : "refused") : "could not be answered"])
    }
}
