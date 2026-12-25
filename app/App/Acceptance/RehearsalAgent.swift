import AppUI
import Core
import Foundation

/// Makes stand-ins for the agent, for rehearsing an acceptance run. Nothing here starts a process.
struct RehearsalAgents: AgentLauncher {
    /// Holds `tray.py` and `bee.py`. Without them the stand-in says so, as a turn that failed.
    var folder: URL?
    var trouble: Bool

    func makeSession(_ launch: AgentLaunch) throws -> any AgentSession {
        RehearsalAgent(launch, designs: folder, trouble: trouble)
    }
}

/// Does what an agent would for the prompts of an acceptance run: writes a tray, makes the clicked
/// divider thicker, gives the size from memory, adds a base. It edits the design in the working
/// folder and calls the app's tools, so that everything after the agent is the real thing. It
/// knows no more than these prompts, and proves nothing about what a live agent does with them.
private actor RehearsalAgent: AgentSession {
    nonisolated let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let launch: AgentLaunch
    private let designs: URL?
    private let trouble: Bool
    private var turn: Task<Void, Never>?
    private var asking: CheckedContinuation<PermissionAnswer?, Never>?

    init(_ launch: AgentLaunch, designs: URL?, trouble: Bool) {
        self.launch = launch
        self.designs = designs
        self.trouble = trouble
        (events, continuation) = AsyncStream.makeStream()
    }

    func start() {
        continuation.yield(.sessionStarted(id: launch.resumeSessionID ?? UUID().uuidString, model: "rehearsal"))
    }

    func send(_ prompt: String) {
        turn = Task {
            do {
                try await play(prompt)
            } catch is CancellationError {
            } catch {
                continuation.yield(.error(AgentFailure(message: "The stand-in could not do its part: \(error.localizedDescription)")))
            }
            continuation.yield(.turnFinished(TurnResult(status: Task.isCancelled ? .cancelled : .completed)))
        }
    }

    func answer(_ permissionID: String, with answer: PermissionAnswer) {
        asking?.resume(returning: answer)
        asking = nil
    }

    func cancel() {
        turn?.cancel()
        asking?.resume(returning: nil)
        asking = nil
    }

    func close() {
        cancel()
        continuation.finish()
    }

    // MARK: its part

    private func play(_ prompt: String) async throws {
        try await Task.sleep(for: .milliseconds(200))
        if prompt.contains("Selected face") {
            say("I’ll make that divider 1 mm (0.04 in) thicker.")
            // As an agent that has stopped answering.
            if trouble { try await Task.sleep(for: .seconds(86_400)) }
            try edit { try Self.raised("DIVIDER", by: 1, in: $0) }
            await use(AgentTools.build)
            say("The divider is 1 mm (0.04 in) thicker, and the outer size is as it was.")
        } else if prompt.hasPrefix("What is") {
            say("The tray is 3.94 × 2.36 × 0.98 in outside.")
        } else if prompt.contains("base under this part") {
            await use(AgentTools.addBase, ["thickness_mm": 2])
            say("The part now stands on a base 2 mm (0.08 in) thick.")
        } else {
            if trouble { await ask(toRun: "curl https://example.com/tray.step") }
            let example = StarterExample.all.first { example in DisplayUnits.allCases.contains { prompt.contains(example.prompt(in: $0)) } }
            guard let designs else { throw CocoaError(.fileNoSuchFile) }
            if example?.isColoured == true { try readTheGuide() }
            let code = try String(contentsOf: designs.appending(component: example?.isColoured == true ? "bee.py" : "tray.py"), encoding: .utf8)
            try edit { _ in code }
            await use(AgentTools.build)
            say(example == nil ? "Here is the tray: 3.94 × 2.36 × 0.98 in, with three compartments." : "This is the stand-in’s own part, and not the \(example!.name) you asked for.")
        }
    }

    private func say(_ text: String) { continuation.yield(.message(text)) }

    /// Opens the guide to colour only if the instructions name it, as an agent would.
    private func readTheGuide() throws {
        let name = "COLOR-GUIDE.md", instructions = try String(contentsOf: launch.workingFolder.appending(component: "AGENTS.md"), encoding: .utf8)
        guard instructions.contains(name) else { return say("The instructions name no guide to colour.") }
        let id = UUID().uuidString, guide = launch.workingFolder.appending(component: name)
        continuation.yield(.toolStarted(id: id, name: "Read", input: ["file_path": .string(guide.path)]))
        let text = try? String(contentsOf: guide, encoding: .utf8)
        continuation.yield(.toolFinished(id: id, ok: text?.isEmpty == false, detail: text ?? "There is no such file."))
    }

    private func edit(_ change: (String) throws -> String) throws {
        let designs = launch.workingFolder.appending(component: "designs")
        guard let name = try FileManager.default.contentsOfDirectory(atPath: designs.path).first(where: { !$0.hasPrefix(".") }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let file = designs.appending(components: name, "part.py"), id = UUID().uuidString
        continuation.yield(.toolStarted(id: id, name: "Edit", input: ["file_path": .string("./designs/\(name)/part.py")]))
        try change(String(contentsOf: file, encoding: .utf8)).write(to: file, atomically: true, encoding: .utf8)
        continuation.yield(.toolFinished(id: id, ok: true, detail: ""))
    }

    private func use(_ tool: AgentTool, _ arguments: JSONValue = [:]) async {
        let id = UUID().uuidString
        continuation.yield(.toolStarted(id: id, name: AgentTools.qualifiedName(tool), input: arguments))
        let result = await launch.tools?.call(tool: tool.name, arguments: arguments)
        continuation.yield(.toolFinished(id: id, ok: result?.isError == false, detail: result?.text ?? "There are no tools."))
    }

    private func ask(toRun command: String) async {
        let id = UUID().uuidString
        continuation.yield(.toolStarted(id: id, name: "Bash", input: ["command": .string(command)]))
        continuation.yield(.permission(PermissionRequest(id: "ask-\(id)", tool: "Bash", summary: command)))
        // Nothing is run, whatever the answer.
        _ = await withCheckedContinuation { asking = $0 }
        continuation.yield(.toolFinished(id: id, ok: false, detail: "The user said no."))
    }

    /// The code with one of its parameters larger.
    private static func raised(_ name: String, by amount: Double, in code: String) throws -> String {
        let line = try Regex("(?m)^\(name) = ([0-9.]+)", as: (Substring, Substring).self)
        guard let match = code.firstMatch(of: line), let value = Double(match.output.1) else { throw CocoaError(.formatting) }
        return code.replacingCharacters(in: match.output.1.startIndex..<match.output.1.endIndex, with: String(value + amount))
    }
}
