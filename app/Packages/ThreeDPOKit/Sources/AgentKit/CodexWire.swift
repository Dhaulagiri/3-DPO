import Core
import Foundation

/// Codex through `codex app-server`: requests, answers and notifications as JSON lines, in the
/// shape of JSON-RPC without its version member.
///
/// Written against the stream of codex-cli 0.180.0 as recorded under `Fixtures/raw/codex`.
struct CodexWire: AgentWire {
    /// The version the recordings were made with and the tests replay.
    static let testedWith = "0.180.0"

    struct Options: Sendable {
        var workingFolder: URL
        /// The thread to pick up again, from an earlier `sessionStarted`.
        var resumeThreadID: String?
        var model: String?
        /// Picks the thread up with Codex's default in place of the model it was last on.
        var returnsToDefaultModel = false
        /// Told the models Codex offers. Such a wire lists them and starts no thread.
        var onModels: (@Sendable ([AgentModel]) -> Void)?
        var toolRelay: ToolRelayCommand?
        /// How long Codex waits for one of the app's tools. Its own limit is too short for a slice.
        var toolTimeLimit: Duration?
        /// Handed over once Codex runs, in place of a sign-in made beforehand.
        var apiKey: APIKey?
        var clientVersion = "0.1"
        /// The limits a conversation's commands run under, by the name `CodexHome` wrote them
        /// under. Codex has to say it took them, or the conversation is not started. `nil` asks
        /// for Codex's own `workspace-write` instead, which lets a command read the whole disk and
        /// write to the Mac's temporary folders: only for playing back sessions recorded that way.
        var limits: String? = CodexHome.limits
    }

    let agentName = "Codex"
    private let options: Options
    private let folder: FolderPaths

    private enum Asked { case initialize, login, models, thread, turn, interrupt }
    private enum Waiting {
        /// Codex wants to run a command or change files. `item` is the tool it belongs to.
        case approval(request: JSONValue, item: String?)
        /// A tool server's question, passed on by Codex.
        case question(request: JSONValue)
    }

    private var requestCount = 0
    private var asked: [Int: Asked] = [:]
    private var threadID: String?
    private var turnID: String?
    /// What Codex has listed so far. It answers in pages.
    private var models: [AgentModel] = []
    private var turn = TurnProgress()
    private var waiting: [String: Waiting] = [:]
    /// Commands refused before Codex had said they began, so that they are not shown twice.
    private var refusedEarly: Set<String> = []
    /// The files each change of this turn touches, by the item it belongs to. Codex names them
    /// when the change begins and not when it asks about it.
    private var changedFiles: [String: [String]] = [:]
    private var interruptAsked = false
    private var interruptSent = false
    /// Tokens used by the turn so far. Codex reports each model call as it ends.
    private var tokens: (input: Int, output: Int)?

    init(_ options: Options) {
        self.options = options
        folder = FolderPaths(options.workingFolder)
    }

    var turnIsRunning: Bool { turn.isRunning }

    // MARK: from the app

    mutating func open() -> WireStep {
        WireStep(messages: [request(.initialize, "initialize", [
            "clientInfo": ["name": "3dpo-app", "title": "3-DPO", "version": .string(options.clientVersion)],
        ])])
    }

    mutating func prompt(_ text: String) -> WireStep {
        guard let threadID else { return WireStep() }
        turn = TurnProgress(isRunning: true)
        (turnID, tokens, interruptAsked, interruptSent) = (nil, nil, false, false)
        return WireStep(messages: [request(.turn, "turn/start", [
            "threadId": .string(threadID), "input": [["type": "text", "text": .string(text)]],
        ])])
    }

    mutating func answer(_ permissionID: String, with answer: PermissionAnswer) -> WireStep {
        guard let asked = waiting.removeValue(forKey: permissionID) else { return WireStep() }
        turn.requests.removeAll { $0 == permissionID }
        switch asked {
        case .approval(let request, _):
            // Codex does not list `decline` among the answers it offers for a command, but it takes
            // it: the command ends as declined and the turn carries on.
            return WireStep(messages: [["id": request, "result": ["decision": answer == .allow ? "accept" : "decline"]]])
        case .question(let request):
            return WireStep(messages: [["id": request, "result": answer == .allow ? Self.accepted : ["action": "decline"]]])
        }
    }

    mutating func cancel() -> WireStep {
        guard turn.isRunning else { return WireStep() }
        interruptAsked = true
        return WireStep(messages: interruptIfPossible())
    }

    mutating func processEnded(_ message: String) -> WireStep {
        var step = WireStep(events: [.error(AgentFailure(message: message, sessionEnded: true))])
        if turn.isRunning { step.events += endTurn(.failed) }
        return step
    }

    private static let accepted: JSONValue = ["action": "accept", "content": [:]]

    private mutating func request(_ kind: Asked, _ method: String, _ parameters: JSONValue) -> JSONValue {
        requestCount += 1
        asked[requestCount] = kind
        return ["id": .number(Double(requestCount)), "method": .string(method), "params": parameters]
    }

    /// The interrupt needs the turn's id, which arrives a moment after the prompt is sent.
    private mutating func interruptIfPossible() -> [JSONValue] {
        guard interruptAsked, !interruptSent, let threadID, let turnID else { return [] }
        interruptSent = true
        return [request(.interrupt, "turn/interrupt", ["threadId": .string(threadID), "turnId": .string(turnID)])]
    }

    private mutating func loginRequest(_ key: APIKey) -> JSONValue {
        request(.login, "account/login/start", ["type": "apiKey", "apiKey": .string(key.reveal())])
    }

    /// Once Codex knows whose account it is. A model that was chosen is looked for among the ones
    /// Codex offers before anything is sent to it, hidden ones included.
    private mutating func next() -> JSONValue {
        options.onModels != nil || options.model != nil || options.returnsToDefaultModel ? modelsRequest(after: nil) : threadRequest(model: nil)
    }

    private mutating func modelsRequest(after cursor: String?) -> JSONValue {
        var parameters: [String: JSONValue] = ["includeHidden": .bool(options.onModels == nil)]
        if let cursor { parameters["cursor"] = .string(cursor) }
        return request(.models, "model/list", .object(parameters))
    }

    private mutating func listed(_ result: JSONValue?, error: String?) -> WireStep {
        if let error {
            // For a chosen model too: without the list there is no telling whether it would be used.
            return WireStep(start: .failed(AgentFailure(message: "Codex could not say which models there are: \(error).", sessionEnded: true)))
        }
        models += (result?["data"]?.arrayValue ?? []).compactMap { entry in
            guard let id = entry["model"]?.stringValue ?? entry["id"]?.stringValue else { return nil }
            return AgentModel(id: id, name: entry["displayName"]?.stringValue ?? AgentKind.shownModel(id), isDefault: entry["isDefault"] == true)
        }
        if let cursor = result?["nextCursor"]?.stringValue, !cursor.isEmpty { return WireStep(messages: [modelsRequest(after: cursor)]) }
        if let onModels = options.onModels {
            onModels(models)
            return WireStep(start: .ready)
        }
        if let model = options.model, !models.contains(where: { $0.id == model }) {
            return WireStep(start: .failed(.rejected(model: model, by: .codex, sessionEnded: true)))
        }
        return WireStep(messages: [threadRequest(model: options.model ?? models.first(where: \.isDefault)?.id)])
    }

    /// `thread/start`, or `thread/resume` for a thread from before the app restarted.
    private mutating func threadRequest(model: String?) -> JSONValue {
        var parameters: [String: JSONValue] = [
            "cwd": .string(options.workingFolder.path),
            // Commands run inside the working folder without asking; only a request to leave it
            // reaches the user, and it reaches the user, not Codex's own reviewer.
            "approvalPolicy": "on-request", "approvalsReviewer": "user",
        ]
        // Naming a sandbox here would put it in place of the limits in Codex's home.
        if options.limits == nil { parameters["sandbox"] = "workspace-write" }
        if let relay = options.toolRelay {
            var server: [String: JSONValue] = ["command": .string(relay.executable.path), "args": .array(relay.arguments.map(JSONValue.string))]
            if !relay.environment.isEmpty { server["env"] = .object(relay.environment.mapValues(JSONValue.string)) }
            if let limit = options.toolTimeLimit { server["tool_timeout_sec"] = .number(Double(limit.components.seconds)) }
            parameters["config"] = ["mcp_servers": [AgentTools.serverName: .object(server)]]
        }
        if let model { parameters["model"] = .string(model) }
        guard let thread = options.resumeThreadID else { return request(.thread, "thread/start", .object(parameters)) }
        parameters["threadId"] = .string(thread)
        // Without the earlier turns, which the app keeps itself. Codex has deprecated sending them.
        parameters["excludeTurns"] = true
        return request(.thread, "thread/resume", .object(parameters))
    }

    // MARK: from Codex

    mutating func receive(_ line: Data) -> WireStep {
        guard let message = try? JSONValue(data: line) else { return WireStep() }
        if let method = message["method"]?.stringValue {
            if let id = message["id"], id != .null {
                return asks(method, id: id, message["params"] ?? [:])
            }
            return notifies(method, message["params"] ?? [:])
        }
        guard let id = message["id"]?.intValue, let kind = asked.removeValue(forKey: id) else { return WireStep() }
        return answered(kind, result: message["result"], error: message["error"]?["message"]?.stringValue ?? message["error"].map { _ in "it did not say why" })
    }

    private mutating func answered(_ kind: Asked, result: JSONValue?, error: String?) -> WireStep {
        var step = WireStep()
        switch kind {
        case .initialize:
            if let error {
                step.start = .failed(AgentFailure(message: "Codex did not start: \(error).", sessionEnded: true))
            } else {
                step.messages = [["method": "initialized"], options.apiKey.map { loginRequest($0) } ?? next()]
            }
        case .login:
            if let error {
                step.start = .failed(AgentFailure(message: "Codex did not take the API key: \(error).", sessionEnded: true))
            } else {
                step.messages = [next()]
            }
        case .models:
            step = listed(result, error: error)
        case .thread:
            if let limits = options.limits, error == nil, result?["activePermissionProfile"]?["id"]?.stringValue != limits {
                // An older Codex does not know the limits and a newer one may read them otherwise.
                // Either would run its commands under looser ones of its own.
                step.start = .failed(AgentFailure(
                    message: "Codex did not take the limits 3-DPO sets on what its commands may read and change, so it was not started. 3-DPO was written for Codex \(Self.testedWith), and the one on this Mac may be older or newer.",
                    sessionEnded: true))
            } else if let id = result?["thread"]?["id"]?.stringValue {
                threadID = id
                step.events.append(.sessionStarted(id: id, model: result?["model"]?.stringValue ?? result?["thread"]?["model"]?.stringValue ?? ""))
                step.start = .ready
            } else {
                let what = options.resumeThreadID == nil ? "Codex did not start a conversation" : "Codex could not pick up the earlier conversation"
                step.start = .failed(AgentFailure(message: "\(what): \(error ?? "it did not say why").", sessionEnded: true))
            }
        case .turn:
            if let error {
                step.events.append(.error(AgentFailure(message: "Codex did not take the prompt: \(error).")))
                step.events += endTurn(.failed)
            } else if let id = result?["turn"]?["id"]?.stringValue {
                turnID = turnID ?? id
                step.messages = interruptIfPossible()
            }
        case .interrupt:
            break
        }
        return step
    }

    /// Codex documents no sign of its own for a model the service turns down in the middle of a
    /// turn, so a problem that names the chosen model is taken for one.
    private func failure(_ problem: String) -> AgentFailure {
        AgentFailure(message: "Codex: \(problem)", rejectedModel: options.model.flatMap { problem.contains($0) ? $0 : nil })
    }

    private mutating func notifies(_ method: String, _ parameters: JSONValue) -> WireStep {
        var step = WireStep()
        let item = parameters["item"] ?? [:]
        switch method {
        case "turn/started":
            turnID = turnID ?? parameters["turn"]?["id"]?.stringValue
            step.messages = interruptIfPossible()
        case "item/agentMessage/delta":
            step.events += turn.text(parameters["delta"]?.stringValue ?? "")
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            if let thinking = parameters["delta"]?.stringValue, !thinking.isEmpty { step.events.append(.thinking(thinking)) }
        case "item/started":
            if let id = item["id"]?.stringValue, item["type"] == "fileChange" { changedFiles[id] = Self.files(in: item["changes"]) }
            if item["type"] == "agentMessage" {
                step.events += turn.newMessage()
            } else if let id = item["id"]?.stringValue, !refusedEarly.contains(id), let (name, input) = tool(item) {
                turn.tools.append(id)
                step.events.append(.toolStarted(id: id, name: name, input: folder.shortened(input)))
            }
        case "item/fileChange/patchUpdated":
            if let id = parameters["itemId"]?.stringValue { changedFiles[id] = Self.files(in: parameters["changes"]) }
        case "item/completed":
            guard let id = item["id"]?.stringValue, tool(item) != nil, let open = turn.tools.firstIndex(of: id) else { break }
            // Stopped with its request still unanswered: the request goes first.
            for (request, asked) in waiting {
                if case .approval(_, let item) = asked, item == id { step.events += withdraw(request) }
            }
            turn.tools.remove(at: open)
            let status = item["status"]?.stringValue ?? ""
            let ok = status != "failed" && status != "declined" && (item["exitCode"]?.intValue ?? 0) == 0
            var detail = item["aggregatedOutput"]?.stringValue ?? ""
            if let content = item["result"]?["content"]?.arrayValue {
                detail = content.compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
            }
            if let error = item["error"], error != .null {
                detail = error["message"]?.stringValue ?? "It failed."
            }
            step.events.append(.toolFinished(id: id, ok: ok, detail: String(folder.shortened(detail).prefix(longestToolDetail))))
        case "thread/tokenUsage/updated":
            // Outside a turn this repeats the last figures of a thread that was picked up again.
            guard turn.isRunning, let last = parameters["tokenUsage"]?["last"] else { break }
            tokens = ((tokens?.input ?? 0) + (last["inputTokens"]?.intValue ?? 0), (tokens?.output ?? 0) + (last["outputTokens"]?.intValue ?? 0))
        case "serverRequest/resolved":
            // After a cancel this can arrive when the turn is already over, and then says nothing new.
            if let id = parameters["requestId"]?.idText { step.events += withdraw("codex-\(id)") }
        case "model/rerouted":
            if let from = parameters["fromModel"]?.stringValue, let to = parameters["toModel"]?.stringValue {
                step.events.append(.modelSwitched(from: from, to: to))
            }
        case "turn/completed":
            guard turn.isRunning else { break }
            switch parameters["turn"]?["status"]?.stringValue {
            case "completed": step.events += endTurn(.completed)
            case "interrupted": step.events += endTurn(.cancelled)
            default:
                let problem = parameters["turn"]?["error"]?["message"]?.stringValue ?? "The turn failed."
                step.events.append(.error(failure(problem)))
                step.events += endTurn(.failed)
            }
        case "error":
            // Codex says when it will try again by itself; only the last failure is worth showing.
            if parameters["willRetry"] != true {
                step.events.append(.error(failure(parameters["error"]?["message"]?.stringValue ?? "something went wrong.")))
            }
        default:
            break
        }
        return step
    }

    private mutating func asks(_ method: String, id: JSONValue, _ parameters: JSONValue) -> WireStep {
        var step = WireStep()
        let permission = "codex-\(id.idText ?? "?")"
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            let command = parameters["command"]?.stringValue
            let actions = parameters["commandActions"]?.arrayValue ?? []
            // The whole command, and each part of it as Codex reads it.
            if let refusal = ([command] + actions.map { $0["command"]?.stringValue }).lazy.compactMap({ $0.flatMap(CommandRefusal.init) }).first {
                step.messages.append(["id": id, "result": ["decision": "decline"]])
                step.events += refused(command ?? "", item: parameters["itemId"]?.stringValue ?? permission, saying: refusal.message)
                break
            }
            // What would really happen. The parts Codex reads in a command and the reason it gives
            // are its own account of it, so they stand in only where there is nothing else.
            let isCommand = method.contains("command")
            var summary: String
            var input: [String: JSONValue] = [:]
            if isCommand {
                summary = command.map(Self.withoutShell) ?? parameters["reason"]?.stringValue ?? "a command Codex did not name"
                input["command"] = command.map { .string(folder.shortened($0)) }
            } else {
                let files = parameters["itemId"]?.stringValue.flatMap { changedFiles[$0] } ?? []
                summary = files.isEmpty ? "files Codex did not name" : files.joined(separator: "\n")
                if !files.isEmpty { input["file_path"] = .string(folder.shortened(files.joined(separator: ", "))) }
                if let root = parameters["grantRoot"]?.stringValue {
                    summary += "\nand from now on anything in \(root)"
                    input["grant_root"] = .string(folder.shortened(root))
                }
            }
            waiting[permission] = .approval(request: id, item: parameters["itemId"]?.stringValue)
            turn.requests.append(permission)
            step.events.append(.permission(PermissionRequest(
                id: permission, tool: isCommand ? "Bash" : "Edit", summary: folder.shortened(summary), input: .object(input))))
        case "mcpServer/elicitation/request":
            let meta = parameters["_meta"]
            let server = parameters["serverName"]?.stringValue ?? ""
            let tool = meta?["tool_name"]?.stringValue
            if isOwnToolCall(parameters) {
                // The app's own tools are the user's own request. Nothing else is answered here.
                // Once the user has said stop, the answer is no: the question can cross with the
                // stop on its way, and a build or a slice must not start after it.
                step.messages.append(["id": id, "result": interruptAsked ? ["action": "decline"] : Self.accepted])
            } else {
                waiting[permission] = .question(request: id)
                turn.requests.append(permission)
                step.events.append(.permission(PermissionRequest(
                    id: permission, tool: "mcp__\(server)" + (tool.map { "__\($0)" } ?? ""),
                    summary: parameters["message"]?.stringValue ?? "Use a tool from \(server)?", input: meta?["tool_params"])))
            }
        default:
            // Codex waits for an answer to anything it asks, so something unknown gets a refusal.
            step.messages.append(["id": id, "error": ["code": -32601, "message": .string("3-DPO does not answer \(method).")]])
        }
        return step
    }

    /// Shows a command that was refused without a card as a tool that failed, with the reason.
    /// Codex reports the command as declined a moment later, without a reason, which then says
    /// nothing new.
    private mutating func refused(_ command: String, item: String, saying reason: String) -> [AgentEvent] {
        var events: [AgentEvent] = []
        if let open = turn.tools.firstIndex(of: item) {
            turn.tools.remove(at: open)
        } else {
            refusedEarly.insert(item)
            events.append(.toolStarted(id: item, name: "Bash", input: ["command": .string(folder.shortened(command))]))
        }
        return events + [.toolFinished(id: item, ok: false, detail: reason)]
    }

    /// Whether Codex is asking to call one of the app's own tools. The server's name and the
    /// tool's name must each match exactly: both are set by the app and by Codex, never by the model.
    private func isOwnToolCall(_ parameters: JSONValue) -> Bool {
        guard options.toolRelay != nil, parameters["serverName"]?.stringValue == AgentTools.serverName,
              parameters["_meta"]?["codex_approval_kind"]?.stringValue == "mcp_tool_call",
              let tool = parameters["_meta"]?["tool_name"]?.stringValue else { return false }
        return AgentTools.all.contains { $0.name == tool }
    }

    /// The item as a tool name and input in Claude's vocabulary, so that both agents read alike.
    private func tool(_ item: JSONValue) -> (name: String, input: JSONValue)? {
        switch item["type"]?.stringValue {
        case "commandExecution":
            return ("Bash", ["command": item["command"] ?? ""])
        case "fileChange":
            return ("Edit", ["file_path": .string(Self.files(in: item["changes"]).joined(separator: ", "))])
        case "mcpToolCall":
            return ("mcp__\(item["server"]?.stringValue ?? "")__\(item["tool"]?.stringValue ?? "")", item["arguments"] ?? [:])
        case "webSearch":
            return ("WebSearch", ["query": item["query"] ?? ""])
        case "imageView":
            return ("Read", ["file_path": item["path"] ?? ""])
        default:
            return nil
        }
    }

    /// Every file a change touches, with the new place of one that is moved.
    private static func files(in changes: JSONValue?) -> [String] {
        (changes?.arrayValue ?? []).flatMap { [$0["path"]?.stringValue, $0["kind"]?["move_path"]?.stringValue].compactMap(\.self) }
    }

    /// The command inside `/bin/zsh -lc '…'`, which is how Codex runs every command. Only when all
    /// of it is one quoted text given to one of the system's shells; anything else stays as it is.
    private static func withoutShell(_ command: String) -> String {
        guard let match = command.wholeMatch(of: /\/(?:usr\/)?bin\/(?:zsh|bash|sh) -lc '([^']+)'/) else { return command }
        return String(match.1)
    }

    private mutating func withdraw(_ permission: String) -> [AgentEvent] {
        guard waiting.removeValue(forKey: permission) != nil else { return [] }
        turn.requests.removeAll { $0 == permission }
        return [.permissionWithdrawn(id: permission)]
    }

    /// Codex does not report the end of a tool call that was cancelled, so whatever is still open
    /// is closed here, and marked by how the turn ended.
    private mutating func endTurn(_ status: TurnStatus) -> [AgentEvent] {
        for id in turn.requests { waiting.removeValue(forKey: id) }
        let result = TurnResult(status: status, inputTokens: tokens?.input, outputTokens: tokens?.output)
        (turnID, tokens, interruptAsked, interruptSent) = (nil, nil, false, false)
        changedFiles = [:]
        return turn.end(status) + [.turnFinished(result)]
    }
}
