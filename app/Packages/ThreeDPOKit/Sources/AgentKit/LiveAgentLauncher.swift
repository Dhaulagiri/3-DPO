// Agent sessions: the Claude and Codex adapters behind `Core.AgentSession`.

import Core
import Foundation
import Synchronization

/// Starts real agents: Claude Code and Codex as child processes of the app.
///
/// A session made here does nothing until `start()`. The agent it starts is a direct child of
/// the app in a process group of its own, and is killed with the app however the app ends.
public struct LiveAgentLauncher: AgentLauncher {
    public struct Configuration: Sendable {
        /// The `claude` and `codex` programs, or `nil` where one is not installed.
        public var claude: URL?
        public var codex: URL?
        /// Codex's home for the app, kept apart from the user's own. It must last between runs:
        /// Codex keeps its threads there.
        public var codexHome: URL
        /// The same for sessions with an API key. See `CodexHome`.
        public var codexKeyHome: URL
        /// The key to hand to an agent that starts now, or `nil` for the user's own sign-in.
        public var key: @Sendable (AgentKind) throws -> APIKey? = { _ in nil }
        /// How long an agent waits for one of the app's tools. Longer than the app's own limit on
        /// a slice, so that the app's message is the one the user sees. Codex's own limit is 60
        /// seconds, which a slice can pass.
        public var toolTimeLimit = Duration.seconds(1200)
        /// How long an agent has from launch until it is ready for a prompt.
        public var startTimeLimit = Duration.seconds(90)
        /// The environment the agents' own is made from. See `AgentEnvironment`.
        public var environment: [String: String]
        /// The limits Codex's commands run under; see `CodexWire.Options.limits`. Not the app's to
        /// change: `nil` is for tests that play back sessions recorded before there were any.
        var codexLimits: String? = CodexHome.limits

        /// `environment` is the app's own unless a test says otherwise.
        public init(claude: URL?, codex: URL?, environment: [String: String] = ProcessInfo.processInfo.environment) {
            self.claude = claude
            self.codex = codex
            self.environment = environment
            codexHome = FileManager.default.homeDirectoryForCurrentUser.appending(path: AgentKind.codexHome)
            codexKeyHome = codexHome.deletingLastPathComponent().appending(path: "Codex with API key")
        }
    }

    /// The version of each agent's program whose recorded stream the adapters are tested against.
    public static let testedVersions: [AgentKind: String] = [.claude: ClaudeWire.testedWith, .codex: CodexWire.testedWith]

    public var configuration: Configuration

    public init(_ configuration: Configuration) {
        self.configuration = configuration
    }

    public func makeSession(_ launch: AgentLaunch) throws -> any AgentSession {
        try session(launch)
    }

    private func session(_ launch: AgentLaunch, onModels: (@Sendable ([AgentModel]) -> Void)? = nil) throws -> LiveAgentSession {
        switch launch.kind {
        case .claude: try claude(launch, onModels)
        case .codex: try codex(launch, onModels)
        }
    }

    /// Starts the agent's program, which lists its models as it starts or when asked, and closes it
    /// again. It gets no prompt, so nothing is sent to a model.
    public func models(of agent: AgentKind) async throws -> [AgentModel] {
        // An empty folder: there is no design to work on.
        let folder = FileManager.default.temporaryDirectory.appending(path: "3dpo-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let found = Mutex<[AgentModel]>([])
        let session = try session(AgentLaunch(kind: agent, workingFolder: folder)) { models in found.withLock { $0 = models } }
        do { try await session.start() } catch {
            await session.close()
            throw error
        }
        await session.close()
        return found.withLock { $0 }
    }

    private func claude(_ launch: AgentLaunch, _ onModels: (@Sendable ([AgentModel]) -> Void)?) throws -> LiveAgentSession {
        guard let program = configuration.claude else {
            throw AgentFailure(message: "Claude Code is not installed on this Mac.", sessionEnded: true)
        }
        // Claude reads its tool servers from a file, which lasts as long as the session.
        let folder = FileManager.default.temporaryDirectory.appending(path: "3dpo-claude-\(UUID().uuidString)")
        let tools = launch.toolRelay.map { relay in (file: folder.appending(path: "tools.json"), text: Self.toolServers(relay)) }
        var added = [String: String]()
        // Claude's own limit is far longer; said outright so that it does not depend on a default.
        if launch.toolRelay != nil { added["MCP_TOOL_TIMEOUT"] = String(configuration.toolTimeLimit.components.seconds * 1000) }
        // With a model the account cannot use, the request fails and does not go to another one.
        if launch.model != nil { added["CLAUDE_CODE_DISABLE_MODEL_ACCESS_FALLBACK"] = "1" }
        let key = try configuration.key(.claude)
        if let key {
            added["ANTHROPIC_API_KEY"] = key.reveal()
            // Claude Code then keeps it from what it starts itself: its shell and the app's tool relay.
            added["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "1"
        }
        let instructions = launch.workingFolder.appending(path: "CLAUDE.md")
        let settings = launch.workingFolder.appending(path: ClaudeWire.settingsFolder)
        let command = LiveAgentSession.Command(
            executable: program,
            arguments: ClaudeWire.arguments(
                workingFolder: launch.workingFolder,
                instructions: FileManager.default.fileExists(atPath: instructions.path) ? instructions : nil,
                mcpConfig: tools?.file, toolNames: tools == nil ? [] : AgentTools.all.map(AgentTools.qualifiedName),
                resume: launch.resumeSessionID, model: launch.model ?? (launch.returnsToDefaultModel ? ClaudeWire.defaultModel : nil), effort: launch.effort),
            environment: AgentEnvironment.child(of: configuration.environment, program: program, adding: added),
            workingFolder: launch.workingFolder,
            key: key,
            prepare: {
                // Nothing of the app's is kept there. Claude is told to load no settings, and this
                // way there are none left by an earlier session either.
                try? FileManager.default.removeItem(at: settings)
                guard let tools else { return }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try tools.text.write(to: tools.file, options: .atomic)
            },
            started: launch.agentStarted,
            cleanUp: { try? FileManager.default.removeItem(at: folder) })
        return LiveAgentSession(
            wire: ClaudeWire(workingFolder: launch.workingFolder, resume: launch.resumeSessionID, model: launch.model, onModels: onModels),
            command: command, startTimeLimit: configuration.startTimeLimit, traffic: traffic(of: "claude", command))
    }

    private func codex(_ launch: AgentLaunch, _ onModels: (@Sendable ([AgentModel]) -> Void)?) throws -> LiveAgentSession {
        guard let program = configuration.codex else {
            throw AgentFailure(message: "Codex is not installed on this Mac.", sessionEnded: true)
        }
        let key = try configuration.key(.codex)
        var home = key == nil ? CodexHome(folder: configuration.codexHome) : CodexHome(folder: configuration.codexKeyHome, access: .apiKey)
        home.program = program
        // A folder of its own for the temporary files of the commands Codex runs. The Mac's, which
        // Codex would let them write to, is where the app keeps what its other windows' agents and
        // tools are started from. zsh, which Codex runs every command in, keeps its own in `/tmp`
        // unless told otherwise, and that is closed to it as well.
        let temporary = FileManager.default.temporaryDirectory.appending(path: "3dpo-codex-\(UUID().uuidString)")
        let added = ["CODEX_HOME": home.folder.path, "TMPDIR": temporary.path + "/", "TMPPREFIX": temporary.appending(path: "zsh").path]
        let command = LiveAgentSession.Command(
            executable: program,
            arguments: ["app-server"],
            environment: AgentEnvironment.child(of: configuration.environment, program: program, adding: added),
            workingFolder: launch.workingFolder,
            key: key,
            prepare: { [home] in
                try home.prepareToStart()
                do {
                    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                } catch {
                    throw AgentFailure(message: "A folder for Codex’s temporary files could not be made: \(error.localizedDescription)", sessionEnded: true)
                }
            },
            started: launch.agentStarted,
            cleanUp: { [home] in
                home.removeLogin()
                try? FileManager.default.removeItem(at: temporary)
            })
        let wire = CodexWire(.init(
            workingFolder: launch.workingFolder, resumeThreadID: launch.resumeSessionID, model: launch.model,
            returnsToDefaultModel: launch.returnsToDefaultModel, onModels: onModels, toolRelay: launch.toolRelay, toolTimeLimit: configuration.toolTimeLimit, apiKey: key,
            limits: configuration.codexLimits))
        return LiveAgentSession(
            wire: wire, command: command, startTimeLimit: configuration.startTimeLimit, traffic: traffic(of: "codex", command))
    }

    /// The session's recording, if the environment asks for one. See `TrafficLog`.
    private func traffic(of agent: String, _ command: LiveAgentSession.Command) -> TrafficLog? {
        TrafficLog(
            environment: configuration.environment, agent: agent, program: command.executable, arguments: command.arguments,
            workingFolder: command.workingFolder, childEnvironment: command.environment)
    }

    /// The file Claude reads its tool servers from: the app's relay and nothing else.
    static func toolServers(_ relay: ToolRelayCommand) -> Data {
        var server: [String: JSONValue] = [
            "type": "stdio", "command": .string(relay.executable.path), "args": .array(relay.arguments.map(JSONValue.string)),
        ]
        if !relay.environment.isEmpty { server["env"] = .object(relay.environment.mapValues(JSONValue.string)) }
        let servers: JSONValue = ["mcpServers": [AgentTools.serverName: .object(server)]]
        return (try? servers.data()) ?? Data()
    }
}

/// The environment an agent starts with.
enum AgentEnvironment {
    /// Variables that belong to an agent the app itself may have been started from, such as a
    /// terminal inside Claude Code or Codex. An agent that inherits them takes itself for part of
    /// that session. Left out, the agent uses the login the user made with the agent's own program.
    static let prefixesLeftOut = ["CLAUDE", "ANTHROPIC", "CODEX", "OPENAI"]

    /// The app's environment without those, with the program's own folder on the path (an app
    /// opened from the Finder has only the system's folders there) and `adding` on top.
    static func child(of environment: [String: String], program: URL, adding: [String: String]) -> [String: String] {
        var child = environment.filter { name, _ in !prefixesLeftOut.contains { name.hasPrefix($0) } }
        var path = (child["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        for folder in [program.deletingLastPathComponent().path, program.resolvingSymlinksInPath().deletingLastPathComponent().path]
        where !path.contains(folder) {
            path.append(folder)
        }
        child["PATH"] = path.joined(separator: ":")
        return child.merging(adding) { _, added in added }
    }
}
