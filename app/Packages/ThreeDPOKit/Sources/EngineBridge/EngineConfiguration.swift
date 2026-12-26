import Core
import Foundation

/// Where the engine's programs are and how long to wait for them. The app uses the installed
/// Bambu Studio. Python comes with a released app, inside it, and a development build uses the
/// toolkit's own environment.
///
/// `standard()` finds everything with defaults. Each location can be overridden with an
/// environment variable, or by setting the property.
public struct EngineConfiguration: Sendable, Equatable {
    /// The interpreter that has the toolkit. `nil` when none was found.
    public var python: URL?
    /// What every start of the interpreter begins with. `-I` keeps a design folder or a downloaded
    /// file from shadowing the toolkit's modules (docs/worker-protocol.md).
    public var pythonFlags = ["-I"]
    public var workerArguments = ["-m", "threedpo.worker"]
    /// The process that reads a sliced file layer by layer.
    public var layerReaderArguments = ["-m", "threedpo.layers"]
    public var bambuStudio: URL
    public var bambuConnect: URL
    /// Set when a variable names the agent's program outright; otherwise `commandFolders` is searched.
    public var claude: URL?
    public var codex: URL?
    public var commandFolders: [URL]
    public var timeLimits = TimeLimits()

    /// How long a request may take before its worker is stopped. A design's code can loop for
    /// ever, and nothing else would end it.
    public struct TimeLimits: Sendable, Equatable {
        /// Starting the worker, which imports build123d. The first import on a Mac is slow.
        public var start = Duration.seconds(120)
        public var live = Duration.seconds(60)
        /// Full builds and work on model files.
        public var build = Duration.seconds(300)
        /// Longer than the toolkit's own limit on the slicer, whose message is the better one.
        public var slice = Duration.seconds(900)
        /// Reading a sliced file layer by layer. The largest prints take some ten seconds.
        public var layers = Duration.seconds(120)
        /// Everything that runs no design code.
        public var quick = Duration.seconds(30)

        public init() {}
    }

    /// Names of the environment variables that override a location.
    public enum Variable {
        /// The toolkit's folder: the one with `pyproject.toml` and `src/threedpo`.
        public static let root = "THREEDPO_ROOT"
        public static let python = "THREEDPO_PYTHON"
        public static let bambuStudio = "THREEDPO_BAMBU_STUDIO"
        public static let bambuConnect = "THREEDPO_BAMBU_CONNECT"
        public static let claude = "THREEDPO_CLAUDE"
        public static let codex = "THREEDPO_CODEX"
    }

    #if DEBUG
    static let isDevelopmentBuild = true
    #else
    static let isDevelopmentBuild = false
    #endif

    /// Where a development build looks for the toolkit it sits inside. A released app does not
    /// look: it would run whatever Python the folders around it hold.
    public static var developmentStartingPoints: [URL] {
        isDevelopmentBuild ? [Bundle.main.bundleURL, URL(filePath: FileManager.default.currentDirectoryPath)] : []
    }

    /// Python inside the app's resources, where scripts/release-build.sh puts it.
    static let bundledPython = "python/bin/python3"

    /// The defaults, with overrides from the environment. Without one, Python is the one in the
    /// app's `resources`, or else the toolkit's in the folders above `startingPoints`.
    public static func standard(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resources: URL? = Bundle.main.resourceURL,
        startingPoints: [URL] = developmentStartingPoints
    ) -> EngineConfiguration {
        func override(_ name: String) -> URL? {
            guard let path = environment[name], !path.isEmpty else { return nil }
            return URL(filePath: (path as NSString).expandingTildeInPath)
        }
        func environmentPython(_ toolkit: URL) -> URL { toolkit.appending(path: ".venv/bin/python") }
        let named = override(Variable.python) ?? override(Variable.root).map(environmentPython)
        let bundled = resources?.appending(path: bundledPython)
        let isBundled = named == nil && bundled.map(isProgram) == true
        // An app opened from the Finder gets a short PATH without the folders the agents install to.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let folders = (environment["PATH"] ?? "").split(separator: ":").map { URL(filePath: String($0)) }
            + [home.appending(path: ".local/bin"), URL(filePath: "/opt/homebrew/bin"), URL(filePath: "/usr/local/bin")]
        var configuration = EngineConfiguration(
            python: isBundled ? bundled : named ?? startingPoints.lazy.compactMap(toolkitFolder(above:)).first.map(environmentPython),
            bambuStudio: override(Variable.bambuStudio) ?? URL(filePath: "/Applications/BambuStudio.app"),
            bambuConnect: override(Variable.bambuConnect) ?? URL(filePath: "/Applications/Bambu Connect.app"),
            claude: override(Variable.claude), codex: override(Variable.codex), commandFolders: folders)
        // Python would add the modules it compiles to the app, which breaks the app's signature.
        if isBundled { configuration.pythonFlags.append("-B") }
        return configuration
    }

    public init(
        python: URL?, bambuStudio: URL, bambuConnect: URL, claude: URL? = nil, codex: URL? = nil, commandFolders: [URL] = []
    ) {
        self.python = python
        self.bambuStudio = bambuStudio
        self.bambuConnect = bambuConnect
        self.claude = claude
        self.codex = codex
        self.commandFolders = commandFolders
    }

    private static func toolkitFolder(above start: URL) -> URL? {
        var folder = start.standardizedFileURL
        while folder.pathComponents.count > 1 {
            if ["pyproject.toml", "src/threedpo"].allSatisfy({ FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }) {
                return folder
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    // MARK: finding the programs

    /// Looks for one program. Starts nothing.
    public func status(of tool: ExternalTool) -> ToolStatus {
        switch tool {
        case .python:
            guard let python else { return .missing(lookedIn: Self.isDevelopmentBuild ? "the folders above the app" : "the app itself") }
            return program(python, detail: Self.environmentVersion(python))
        case .bambuStudio: return app(bambuStudio)
        case .bambuConnect: return app(bambuConnect)
        case .claude: return command("claude", override: claude)
        case .codex: return command("codex", override: codex)
        }
    }

    /// A program's location, or `EngineError.missing`.
    public func locate(_ tool: ExternalTool) throws -> URL {
        switch status(of: tool) {
        case .found(let url, _): return url
        case .missing(let lookedIn): throw EngineError.missing(tool, lookedIn: lookedIn)
        }
    }

    /// Every program the app depends on, for Settings and the first-run check.
    public func environmentReport() -> EnvironmentReport {
        EnvironmentReport(tools: Dictionary(uniqueKeysWithValues: ExternalTool.allCases.map { ($0, status(of: $0)) }))
    }

    private func program(_ url: URL, detail: String? = nil) -> ToolStatus {
        Self.isProgram(url) ? .found(at: url, detail: detail) : .missing(lookedIn: abbreviatingHome(url.path))
    }

    private func app(_ url: URL) -> ToolStatus {
        guard let bundle = Bundle(url: url), let executable = bundle.executableURL, Self.isProgram(executable) else {
            return .missing(lookedIn: abbreviatingHome(url.path))
        }
        return .found(at: url, detail: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
    }

    private func command(_ name: String, override: URL?) -> ToolStatus {
        if let override { return program(override) }
        if let found = commandFolders.map({ $0.appending(component: name) }).first(where: Self.isProgram) {
            return .found(at: found, detail: nil)
        }
        var seen: Set<String> = []
        let folders = commandFolders.map { abbreviatingHome($0.path) }.filter { seen.insert($0).inserted }
        return .missing(lookedIn: folders.joined(separator: ", "))
    }

    private static func isProgram(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && !isFolder.boolValue
            && FileManager.default.isExecutableFile(atPath: url.path)
    }

    /// The Python version from the environment's `pyvenv.cfg`, or from the file like it that
    /// scripts/bundle-python.sh writes.
    private static func environmentVersion(_ python: URL) -> String? {
        let folder = python.deletingLastPathComponent().deletingLastPathComponent()
        let files = ["pyvenv.cfg", "python-version.txt"].map { folder.appending(component: $0) }
        guard let text = files.lazy.compactMap({ try? String(contentsOf: $0, encoding: .utf8) }).first else { return nil }
        return text.firstMatch(of: /(?m)^version(?:_info)?\s*=\s*(\S+)/).map { String($0.1) }
    }
}

/// The home folder shown as `~`: messages end up in transcripts, which documents store.
func abbreviatingHome(_ text: String) -> String {
    text.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
}
