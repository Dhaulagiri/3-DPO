import Core
import Foundation

/// Claude Code as one long-lived `claude -p` process, with JSON lines in both directions.
///
/// Written against the stream of `claude` 2.1.352 as recorded under `Fixtures/raw/claude`.
struct ClaudeWire: AgentWire {
    /// The version the recordings were made with and the tests replay.
    static let testedWith = "2.1.352"

    let agentName = "Claude"
    private let folder: FolderPaths
    private var requestCount = 0
    private var initializeID: String?
    /// The session being picked up again, if any, until Claude names the session itself.
    private let resumedSessionID: String?
    /// The session id from the first `init`, sent out once as `sessionStarted`.
    private var sessionID: String?
    private var turn = TurnProgress()
    /// Asked to stop this turn. Claude ends an interrupted turn the way it ends one that broke.
    private var interruptAsked = false
    private var startedTools: Set<String> = []
    /// The input of each request that is waiting, as Claude sent it: an answer hands it back.
    private var waiting: [String: JSONValue] = [:]
    /// Claude's running total of cost, to find a turn's own share when Claude does not give it.
    private var totalCost: Double?
    /// The model that was asked for, if any.
    private let model: String?
    /// Claude has said in this turn that it cannot use that model.
    private var modelRejected = false
    /// Told the models Claude offers, which it lists as it starts.
    private let onModels: (@Sendable ([AgentModel]) -> Void)?

    init(workingFolder: URL, resume sessionID: String? = nil, model: String? = nil, onModels: (@Sendable ([AgentModel]) -> Void)? = nil) {
        folder = FolderPaths(workingFolder)
        resumedSessionID = sessionID
        self.model = model
        self.onModels = onModels
    }

    var turnIsRunning: Bool { turn.isRunning }

    /// What `--model` takes for the account's own default. A conversation that is picked up again
    /// keeps its last model unless one is named.
    static let defaultModel = "default"

    /// The models in Claude's answer to `initialize`, without the entry for the default.
    static func models(in answer: JSONValue?) -> [AgentModel] {
        (answer?["models"]?.arrayValue ?? []).compactMap { entry in
            guard let id = entry["value"]?.stringValue, id != defaultModel else { return nil }
            return AgentModel(id: id, name: entry["displayName"]?.stringValue ?? AgentKind.shownModel(id))
        }
    }

    /// The arguments after `claude`. `instructions` is the file that tells Claude how to work here.
    static func arguments(
        workingFolder: URL, instructions: URL?, mcpConfig: URL?, toolNames: [String], resume sessionID: String?, model: String?, effort: AgentEffort? = nil
    ) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--include-partial-messages"]
        arguments += ClaudePermissionBridge.arguments
        // No settings from any file. The user's would bring in their skills, hooks and tool servers,
        // and the working folder's could be written by Claude itself: a hook or an allowed `Bash`
        // left there would run at the next start without the app being asked.
        arguments += ["--setting-sources", ""]
        // Without settings Claude does not read the folder's CLAUDE.md either, so it is named here.
        // Claude keeps a conversation's first system prompt unless told not to, and one picked up
        // again needs the instructions as they are now.
        if let instructions { arguments += ["--append-system-prompt-file", instructions.path, "--system-prompt-snapshot", "off"] }
        if let mcpConfig { arguments += ["--mcp-config", mcpConfig.path] }
        arguments += ["--strict-mcp-config"]
        arguments += ["--allowedTools"] + allowedTools(in: workingFolder) + toolNames
        arguments += ["--disallowedTools"] + disallowedTools + settingsRules(in: workingFolder)
        if let model { arguments += ["--model", model] }
        if let effort { arguments += ["--effort", effort.rawValue] }
        if let sessionID { arguments += ["--resume", sessionID] }
        return arguments
    }

    /// Used without asking. Files are read and changed without asking only in the working folder:
    /// a `Read` rule covers `Glob` and `Grep` too. A read anywhere else is refused by `ReadRefusal`.
    static func allowedTools(in workingFolder: URL) -> [String] {
        readRules(in: workingFolder) + editRules(in: workingFolder, "**") + ["TodoWrite", "ToolSearch"]
    }
    private static func readRules(in folder: URL) -> [String] {
        FolderPaths(folder).paths.map { "Read(/\($0)/**)" }
    }
    /// Refuses changes to the folder Claude Code would keep its settings in.
    static func settingsRules(in workingFolder: URL) -> [String] {
        editRules(in: workingFolder, settingsFolder + "/**")
    }
    static let settingsFolder = ".claude"

    /// Rules for changing the files that match `pattern` in the folder, one for each way its path
    /// is spelled. An `Edit` rule covers every tool of Claude's that writes files, and `//` begins
    /// an absolute path: with one slash it would be relative to where the settings are.
    private static func editRules(in folder: URL, _ pattern: String) -> [String] {
        FolderPaths(folder).paths.map { "Edit(/\($0)/\(pattern))" }
    }
    /// Never used: a print is started by the user in the app, and nothing here needs git or the web.
    /// Nor a shell at all: the app's tools build, slice and look up what a design needs, and a
    /// shell command could only stop the turn with a card the user cannot judge. `Monitor` runs one too.
    static let disallowedTools = recordedDisallowedTools + ["Bash", "Monitor"]
    /// The ones the recordings were made with. Claude refuses these itself, without asking the
    /// host. The rules match a command's text, so they miss what `CommandRefusal` finds in the
    /// commands Claude does ask about, such as one inside `sh -c`.
    static let recordedDisallowedTools = ["Bash(git *)", "Bash(*3dpo send*)", "Bash(open *)", "Bash(*bambu-connect*)", "WebFetch", "WebSearch"]

    // MARK: from the app

    mutating func open() -> WireStep {
        let (id, message) = control(["subtype": "initialize"])
        initializeID = id
        return WireStep(messages: [message])
    }

    mutating func prompt(_ text: String) -> WireStep {
        turn = TurnProgress(isRunning: true)
        interruptAsked = false
        modelRejected = false
        return WireStep(messages: [[
            "type": "user", "session_id": .string(sessionID ?? resumedSessionID ?? ""), "parent_tool_use_id": nil,
            "message": ["role": "user", "content": [["type": "text", "text": .string(text)]]],
        ]])
    }

    mutating func answer(_ permissionID: String, with answer: PermissionAnswer) -> WireStep {
        guard let input = waiting.removeValue(forKey: permissionID) else { return WireStep() }
        turn.requests.removeAll { $0 == permissionID }
        return WireStep(messages: [ClaudePermissionBridge.answer(to: permissionID, input: input, answer)])
    }

    mutating func cancel() -> WireStep {
        guard turn.isRunning, !interruptAsked else { return WireStep() }
        interruptAsked = true
        return WireStep(messages: [control(["subtype": "interrupt"]).message])
    }

    mutating func processEnded(_ message: String) -> WireStep {
        var step = WireStep(events: [.error(AgentFailure(message: message, sessionEnded: true))])
        if turn.isRunning { step.events += endTurn(TurnResult(status: .failed)) }
        return step
    }

    private mutating func control(_ request: JSONValue) -> (id: String, message: JSONValue) {
        requestCount += 1
        let id = "host-\(requestCount)"
        return (id, ["type": "control_request", "request_id": .string(id), "request": request])
    }

    // MARK: from Claude

    mutating func receive(_ line: Data) -> WireStep {
        guard let message = try? JSONValue(data: line) else { return WireStep() }
        var step = WireStep()
        switch message["type"]?.stringValue {
        case "system":
            // Claude repeats `init` at the start of every turn.
            if message["subtype"] == "init", sessionID == nil, let id = message["session_id"]?.stringValue {
                sessionID = id
                step.events.append(.sessionStarted(id: id, model: message["model"]?.stringValue ?? ""))
            } else if message["subtype"] == "model_refusal_fallback", let from = message["original_model"]?.stringValue, let to = message["fallback_model"]?.stringValue {
                step.events.append(.modelSwitched(from: from, to: to))
            }
        case "stream_event":
            let event = message["event"]
            switch event?["type"]?.stringValue {
            case "content_block_start":
                switch event?["content_block"]?["type"]?.stringValue {
                case "text": step.events += turn.newMessage()
                // Said at the start: Claude may keep its thinking to itself and send none of it.
                case "thinking", "redacted_thinking": step.events.append(.thinking(""))
                default: break
                }
            case "content_block_delta":
                step.events += turn.text(event?["delta"]?["text"]?.stringValue ?? "")
                if let thinking = event?["delta"]?["thinking"]?.stringValue, !thinking.isEmpty {
                    step.events.append(.thinking(thinking))
                }
            default:
                break
            }
        case "assistant":
            if message["error"] == "model_not_found" { modelRejected = true }
            for block in message["message"]?["content"]?.arrayValue ?? [] where block["type"] == "tool_use" {
                guard let id = block["id"]?.stringValue, startedTools.insert(id).inserted else { continue }
                turn.tools.append(id)
                step.events.append(.toolStarted(id: id, name: block["name"]?.stringValue ?? "tool", input: folder.shortened(block["input"] ?? [:])))
            }
        case "user":
            for block in message["message"]?["content"]?.arrayValue ?? [] where block["type"] == "tool_result" {
                guard let id = block["tool_use_id"]?.stringValue, let open = turn.tools.firstIndex(of: id) else { continue }
                turn.tools.remove(at: open)
                let detail = block["content"]?.stringValue
                    ?? (block["content"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
                step.events.append(.toolFinished(id: id, ok: block["is_error"] != true, detail: String(folder.shortened(detail).prefix(longestToolDetail))))
            }
        case "control_request":
            guard let id = message["request_id"]?.stringValue else { break }
            if let reason = ClaudePermissionBridge.refusal(of: message)?.message ?? ReadRefusal(message["request"], folder: folder)?.message {
                step.messages.append(ClaudePermissionBridge.refuse(id, saying: reason))
                step.events += refused(message["request"] ?? [:], id: id, saying: reason)
            } else if let (request, input) = ClaudePermissionBridge.request(in: message, folder: folder) {
                waiting[id] = input
                turn.requests.append(id)
                step.events.append(.permission(request))
            } else {
                // Claude waits for an answer to anything it asks, so something unknown gets a refusal.
                step.messages.append(["type": "control_response", "response": ["subtype": "error", "request_id": .string(id), "error": "3-DPO does not answer this kind of request."]])
            }
        case "control_cancel_request":
            if let id = ClaudePermissionBridge.withdrawnRequest(in: message), waiting.removeValue(forKey: id) != nil {
                turn.requests.removeAll { $0 == id }
                step.events.append(.permissionWithdrawn(id: id))
            }
        case "control_response":
            let response = message["response"]
            guard let id = initializeID, response?["request_id"]?.stringValue == id else { break }
            initializeID = nil
            if response?["subtype"] == "success" {
                onModels?(Self.models(in: response?["response"]))
                step.start = .ready
            } else {
                let problem = response?["error"]?.stringValue ?? "it did not say why"
                step.start = .failed(AgentFailure(message: "Claude did not start: \(problem).", sessionEnded: true))
            }
        case "result":
            step.events += result(message)
        default:
            break
        }
        return step
    }

    /// Shows a command that was refused without a card as a tool that failed, with the reason.
    /// Claude reports the same failure a moment later, which then says nothing new.
    private mutating func refused(_ asked: JSONValue, id: String, saying reason: String) -> [AgentEvent] {
        let tool = asked["tool_use_id"]?.stringValue ?? id
        var events: [AgentEvent] = []
        if startedTools.insert(tool).inserted {
            events.append(.toolStarted(id: tool, name: asked["tool_name"]?.stringValue ?? "tool", input: folder.shortened(asked["input"] ?? [:])))
        }
        turn.tools.removeAll { $0 == tool }
        return events + [.toolFinished(id: tool, ok: false, detail: reason)]
    }

    private mutating func result(_ message: JSONValue) -> [AgentEvent] {
        var events: [AgentEvent] = []
        let subtype = message["subtype"]?.stringValue ?? ""
        let status: TurnStatus
        if subtype == "success", message["is_error"] != true {
            status = .completed
        } else if subtype == "error_during_execution", interruptAsked {
            status = .cancelled
        } else {
            status = .failed
            if modelRejected, let model { return [.error(.rejected(model: model, by: .claude))] + endTurn(TurnResult(status: .failed)) }
            // With `success` and an error, the result is the error's text, such as a refused login.
            let said = subtype == "success" ? message["result"]?.stringValue : nil
            events.append(.error(AgentFailure(message: said ?? "Claude could not finish this turn (\(subtype.replacing("_", with: " "))).")))
        }

        let usage = message["usage"]
        let input = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"].compactMap { usage?[$0]?.intValue }
        // Claude's total runs on across turns and across a restart. Its own figure for this turn
        // is the one to use; the difference of totals stands in when it is missing.
        let total = message["total_cost_usd"]?.doubleValue
        var cost = message["model_usage_since_last_result"]?.objectValue.map { $0.values.compactMap { $0["costUSD"]?.doubleValue }.reduce(0, +) }
        if cost == nil, let total, let totalCost { cost = total - totalCost }
        totalCost = total ?? totalCost

        return events + endTurn(TurnResult(
            status: status, inputTokens: input.isEmpty ? nil : input.reduce(0, +), outputTokens: usage?["output_tokens"]?.intValue,
            costUSD: cost.map { ($0 * 1_000_000).rounded() / 1_000_000 }))
    }

    private mutating func endTurn(_ result: TurnResult) -> [AgentEvent] {
        for id in turn.requests { waiting.removeValue(forKey: id) }
        interruptAsked = false
        return turn.end(result.status) + [.turnFinished(result)]
    }
}

/// How Claude asks the host before it uses a tool, and how the host answers.
///
/// This is behaviour observed in `claude` 2.1.352, not a documented interface: with
/// `--permission-prompt-tool stdio` Claude writes a `control_request` of subtype `can_use_tool`
/// and waits for a `control_response`. Everything that knows those shapes is in this type, so that
/// it can be replaced if a later version does it another way.
enum ClaudePermissionBridge {
    static let testedWith = ClaudeWire.testedWith

    /// What `claude` is started with so that it asks the host.
    static let arguments = ["--permission-prompt-tool", "stdio"]

    /// What Claude is told when the user says no. Claude reads it and carries on without the tool.
    static let refusal = "The user declined this."

    /// The request in a `control_request` line, and the tool input to hand back if it is allowed.
    /// `nil` if the line asks for something else.
    static func request(in message: JSONValue, folder: FolderPaths) -> (request: PermissionRequest, input: JSONValue)? {
        let asked = message["request"]
        guard message["type"] == "control_request", asked?["subtype"] == "can_use_tool", let id = message["request_id"]?.stringValue else { return nil }
        let tool = asked?["tool_name"]?.stringValue ?? "tool"
        let input = asked?["input"] ?? [:]
        // The command or the file says what would happen. Claude's own description of it comes last.
        let summary = ["command", "file_path", "path", "url"].lazy.compactMap { input[$0]?.stringValue }.first
            ?? asked?["description"]?.stringValue ?? tool
        return (PermissionRequest(id: id, tool: tool, summary: folder.shortened(summary), input: folder.shortened(input)), input)
    }

    /// Why the request in a `control_request` line is refused without asking the user, if it is.
    static func refusal(of message: JSONValue) -> CommandRefusal? {
        let asked = message["request"]
        guard asked?["subtype"] == "can_use_tool", let command = asked?["input"]?["command"]?.stringValue else { return nil }
        return CommandRefusal(command: command)
    }

    /// The id of the request that a `control_cancel_request` line withdraws.
    static func withdrawnRequest(in message: JSONValue) -> String? {
        message["type"] == "control_cancel_request" ? message["request_id"]?.stringValue : nil
    }

    static func answer(to id: String, input: JSONValue, _ answer: PermissionAnswer) -> JSONValue {
        switch answer {
        case .allow: respond(to: id, ["behavior": "allow", "updatedInput": input])
        case .deny: refuse(id, saying: refusal)
        }
    }

    static func refuse(_ id: String, saying reason: String) -> JSONValue {
        respond(to: id, ["behavior": "deny", "message": .string(reason)])
    }

    private static func respond(to id: String, _ response: JSONValue) -> JSONValue {
        ["type": "control_response", "response": ["subtype": "success", "request_id": .string(id), "response": response]]
    }
}

/// A read outside the working folder, refused without asking the user. Everything a design needs
/// is in its folder or comes from the app's tools, and a card asking to read some file elsewhere on
/// the Mac is one the user cannot judge.
struct ReadRefusal: Equatable {
    static let tools: Set = ["Read", "Glob", "Grep", "NotebookRead"]

    let path: String

    /// `nil` unless `asked`, a `can_use_tool` request, reads with a path outside the folder.
    init?(_ asked: JSONValue?, folder: FolderPaths) {
        guard asked?["subtype"] == "can_use_tool", let tool = asked?["tool_name"]?.stringValue, Self.tools.contains(tool) else { return nil }
        // Without a path, Glob and Grep look in the working folder, where they need no card.
        guard let path = ["file_path", "path", "notebook_path"].lazy.compactMap({ asked?["input"]?[$0]?.stringValue }).first else { return nil }
        guard !folder.contains(path) else { return nil }
        self.path = path
    }

    var message: String {
        "3-DPO refused this and did not read it: an agent reads only the files in this design's folder. "
            + "Ask build123d_help about build123d, meshdoc or outlines instead of looking for their source."
    }
}
