import Core
import DesignDocument
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import Session

/// One design on the test bench: a session with a scripted agent and the fake engine, an undo
/// manager, and the folder its working folder is made in. Nothing here starts a process.
@MainActor
final class Bench {
    let session: Session
    let undo: UndoManager
    let launcher: ScriptedAgentLauncher
    let engines: Engines
    let folder: URL
    let environment: SessionEnvironment
    /// How many times the session said the document should be saved.
    private(set) var changes = 0
    private(set) var titles: [String] = []
    /// Where the app would find each saved design, by its id. See `saved(as:)`.
    let known = KnownDesigns()

    var state: DesignState { session.state }
    var package: DesignPackage { session.package }
    var engine: FakeEngine { engines.all[0].fake }
    var workingFolder: URL { folder.appending(components: "work", session.record.workingFolder.uuidString) }
    var codeInWorkingFolder: String? {
        try? String(contentsOf: workingFolder.appending(components: "designs", "block", "part.py"), encoding: .utf8)
    }

    static let template = DesignTemplate(
        code: "\"\"\"part: describe what the part is for.\"\"\"\n\nLENGTH = 40\nWIDTH = 20\nHEIGHT = 10\n",
        printerSettings: "[printer]\nmodel = \"P2S\"\n",
        instructions: [.imperial: "The user reads sizes in inches.", .metric: "The user reads sizes in millimetres."],
        guides: ["COLOR-GUIDE.md": "How to lay colour out.", "PICTURE-GUIDE.md": "How to make a picture a part."])

    /// A new design. `fixtures` and `scripts` are the agent sessions it may start, in order.
    convenience init(
        _ fixtures: String..., scripts: [ScriptedSession] = [], units: DisplayUnits = .imperial, faces: Bool = false,
        pace: Duration = .zero, picture: Bool = false, filaments: LoadedFilaments? = nil,
        printNotes: PrintNotes = PrintNotes()
    ) throws {
        let folder = try Fixtures.temporaryFolder("session")
        let launcher = ScriptedAgentLauncher(try fixtures.map(Fixtures.scriptedSession) + scripts, pace: pace)
        try self.init(folder: folder, launcher: launcher, units: units, faces: faces, picture: picture, filaments: filaments, printNotes: printNotes, package: nil, record: nil)
    }

    /// - Parameter agents: What the session asks for its agents, when that is not `launcher` itself.
    init(
        folder: URL, launcher: ScriptedAgentLauncher, agents: (any AgentLauncher)? = nil, units: DisplayUnits = .imperial,
        faces: Bool = false, picture: Bool = false, filaments: LoadedFilaments? = nil, printNotes: PrintNotes = PrintNotes(), package: DesignPackage?, record: SessionRecord?,
        effort: @escaping @Sendable () -> AgentEffort? = { nil }, now: @escaping @Sendable () -> Date = { .now },
        stopWait: Duration? = nil
    ) throws {
        self.folder = folder
        self.launcher = launcher
        let engines = Engines(faces: faces)
        self.engines = engines
        var environment = Self.environment(in: folder, agents: agents ?? launcher, engines: engines, units: units, picture: picture, filaments: filaments)
        environment.now = now
        if let stopWait { environment.stopWait = stopWait }
        environment.effort = effort
        environment.printNotes = { printNotes.relevant(to: $0) }
        environment.findDesign = { [known] in known.files[$0] }
        self.environment = environment
        undo = UndoManager()
        session = Session(package: package ?? Session.newDesign(in: environment), record: record, undoManager: undo, environment: environment)
        session.onChange = { [weak self] in self?.changes += 1 }
        session.onTitleSuggested = { [weak self] in self?.titles.append($0) }
        session.start()
    }

    /// What a session on the bench works in: the given agents, fake engines, and a working
    /// folder under `folder`.
    static func environment(
        in folder: URL, agents: any AgentLauncher, engines: Engines, units: DisplayUnits = .imperial, picture: Bool = false,
        filaments: LoadedFilaments? = nil
    ) -> SessionEnvironment {
        SessionEnvironment(
            agents: agents,
            makeEngine: { engines.make($0) },
            template: template,
            workingFolders: folder.appending(component: "work"),
            picture: picture ? { @Sendable _ in PreviewImage(imageData: Bench.onePixel) } : nil,
            units: { units },
            tweakPause: .milliseconds(30),
            designName: "block",
            filaments: { filaments })
    }

    /// Saves the document to disk, closes it, and opens what was saved as a new session, the way
    /// quitting the app and opening the file again does.
    ///
    /// - Parameter removingWorkingFolder: The working folder is thrown away meanwhile, as it may be.
    func reopened(
        _ fixtures: String..., scripts: [ScriptedSession] = [], units: DisplayUnits = .imperial,
        agents: ((ScriptedAgentLauncher) -> any AgentLauncher)? = nil, removingWorkingFolder: Bool = false
    ) async throws -> Bench {
        try await settle()
        let file = folder.appending(component: "Saved-\(UUID().uuidString).3dpo")
        try package.fileWrapper().write(to: file, options: .atomic, originalContentsURL: nil)
        let record = try JSONDecoder().decode(SessionRecord.self, from: JSONEncoder().encode(session.record))
        await session.close(removingWorkingFolder: removingWorkingFolder)
        let launcher = ScriptedAgentLauncher(try fixtures.map(Fixtures.scriptedSession) + scripts)
        let package = try DesignPackage(fileWrapper: FileWrapper(url: file, options: .immediate))
        return try Bench(folder: folder, launcher: launcher, agents: agents?(launcher), units: units, package: package, record: record)
    }

    /// Saves the document under a name, as the app does, and leaves it open.
    func saved(as name: String) async throws -> URL {
        try await settle()
        let file = folder.appending(component: "\(name).3dpo")
        // With its history, written apart from the live tree, which stays this document's own.
        let whole = try DesignPackage(fileWrapper: FileWrapper(serializedRepresentation: try #require(package.fileWrapper().serializedRepresentation))!).fileWrapper()
        whole.addRegularFile(withContents: try JSONEncoder().encode(session.record), preferredFilename: PackageLayout.session)
        try? FileManager.default.removeItem(at: file)
        try whole.write(to: file, options: .atomic, originalContentsURL: nil)
        return file
    }

    // MARK: driving it

    /// Waits until nothing is in progress.
    func settle(_ location: SourceLocation = #_sourceLocation) async throws {
        try await wait("the design to settle", location) { !self.session.isBusy }
    }

    func wait(_ what: String, _ location: SourceLocation = #_sourceLocation, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            if ContinuousClock.now > deadline {
                Issue.record("Timed out waiting for \(what)", sourceLocation: location)
                throw TimedOut()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    /// What the agent was sent, prompt by prompt.
    func sent() async -> [String] {
        await launcher.sessions.last?.notes.compactMap { if case .prompt(let text) = $0 { text } else { nil } } ?? []
    }

    /// Sends a prompt and waits for everything that follows from it.
    func turn(_ text: String, planFirst: Bool = false, _ location: SourceLocation = #_sourceLocation) async throws {
        session.send(Prompt(text, planFirst: planFirst))
        try await settle(location)
    }

    func set(_ name: String, to value: Double, _ location: SourceLocation = #_sourceLocation) async throws {
        session.setParameter(name, to: .number(value))
        try await settle(location)
    }

    func undoOnce(_ location: SourceLocation = #_sourceLocation) async throws {
        undo.undo()
        try await settle(location)
    }

    func redoOnce(_ location: SourceLocation = #_sourceLocation) async throws {
        undo.redo()
        try await settle(location)
    }

    // MARK: reading it

    var iterations: [Iteration] { package.history }
    var head: Iteration? { package.head.flatMap(package.iteration) }

    var texts: [String] {
        package.transcript.compactMap {
            switch $0.kind {
            case .user(let text, _, _): "user: \(text)"
            case .assistant(let text): "assistant: \(text)"
            case .note(let text): "note: \(text)"
            case .error(let text): "error: \(text)"
            default: nil
            }
        }
    }

    var notes: [String] {
        package.transcript.compactMap { if case .note(let text) = $0.kind { text } else { nil } }
    }

    var permissions: [PermissionCard] {
        package.transcript.compactMap { if case .permission(let card) = $0.kind { card } else { nil } }
    }

    var tools: [ToolActivity] {
        package.transcript.compactMap { if case .activity(let activity) = $0.kind { activity } else { nil } }
    }

    struct TimedOut: Error {}

    nonisolated static let onePixel = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
}

/// The saved designs an app would know of.
@MainActor final class KnownDesigns: Sendable {
    var files: [UUID: URL] = [:]
}

/// The engines a session made, for a test to look at. The first is the design's own; a second
/// is the one that rebuilds an old iteration to show it.
final class Engines: Sendable {
    struct Made: Sendable {
        var fake: FakeEngine
        var faces: FaceEngine?
    }

    private let made = Mutex<[Made]>([])
    private let withFaces: Bool

    init(faces: Bool) { withFaces = faces }

    var all: [Made] { made.withLock { $0 } }

    func make(_ design: DesignLocation) -> any Engine {
        let fake = FakeEngine(design: design)
        let faces = withFaces ? FaceEngine(fake) : nil
        made.withLock { $0.append(Made(fake: fake, faces: faces)) }
        return faces ?? fake
    }
}

/// The fake engine with faces described as the toolkit describes them, so that finding a face
/// again after a rebuild is put to a real test: the box's six flat faces, and a round hole down
/// the middle while the code has a `HOLE_DIAMETER`. The order of the faces changes with the
/// part's height, as face numbers do between real builds.
actor FaceEngine: Engine {
    nonisolated let design: DesignLocation
    private let fake: FakeEngine
    private var faces: [(name: String, signature: FaceSignature)] = []

    init(_ fake: FakeEngine) {
        self.fake = fake
        design = fake.design
    }

    /// The number the last build gave a face, or `nil` if it has no such face.
    func number(of name: String) -> Int? { faces.firstIndex { $0.name == name } }

    private func rebuilt(size: [Double], hole: Double?) {
        let (x, y, z) = (size[0], size[1], size[2])
        func flat(_ name: String, _ centre: [Double], _ normal: [Double], _ area: Double) -> (String, FaceSignature) {
            (name, FaceSignature(type: "plane", vector: centre + [area.squareRoot()] + normal + [0]))
        }
        var all = [
            flat("left", [-x / 2, 0, z / 2], [-1, 0, 0], y * z), flat("right", [x / 2, 0, z / 2], [1, 0, 0], y * z),
            flat("front", [0, -y / 2, z / 2], [0, -1, 0], x * z), flat("back", [0, y / 2, z / 2], [0, 1, 0], x * z),
            flat("bottom", [0, 0, 0], [0, 0, -1], x * y), flat("top", [0, 0, z], [0, 0, 1], x * y),
        ]
        if let hole {
            all.append(("hole", FaceSignature(type: "cylinder", vector: [0, 0, z / 2, (.pi * hole * z).squareRoot(), 0, 0, 0, hole / 2])))
        }
        let turn = Int(z) % all.count
        faces = Array(all[turn...] + all[..<turn])
    }

    private func hole(_ overrides: [String: ParameterValue] = [:]) -> Double? {
        let code = (try? String(contentsOf: design.script, encoding: .utf8)) ?? ""
        guard let match = code.firstMatch(of: /HOLE_DIAMETER = ([0-9.]+)/) else { return nil }
        return overrides["HOLE_DIAMETER"]?.number ?? Double(match.1)
    }

    func liveRebuild(overrides: [String: ParameterValue]) async throws -> LiveRebuild {
        let result = try await fake.liveRebuild(overrides: overrides)
        if case .built(let live) = result { rebuilt(size: live.size, hole: hole(overrides)) }
        return result
    }

    func fullBuild(_ options: BuildOptions) async throws -> FullBuild {
        let result = try await fake.fullBuild(options)
        if case .built(let report) = result { rebuilt(size: report.size, hole: hole()) }
        return result
    }

    func describeFace(_ pick: FacePick) async throws -> FaceReference {
        guard faces.indices.contains(pick.face) else { throw EngineError.requestFailed(message: "no face \(pick.face)") }
        let face = faces[pick.face]
        return FaceReference(label: "The \(face.name)", description: "The \(face.name) of the block.", signature: face.signature)
    }

    func describeSpot(_ pick: FacePick) async throws -> SpotReference? { try await fake.describeSpot(pick) }

    /// The nearest face of the same kind, however far away: what the toolkit does.
    func resolve(_ signature: FaceSignature) async throws -> Int? {
        func distance(_ other: FaceSignature) -> Double {
            zip(signature.vector, other.vector).map { ($0 - $1) * ($0 - $1) }.reduce(0, +)
        }
        return faces.indices.filter { faces[$0].signature.type == signature.type }
            .min { distance(faces[$0].signature) < distance(faces[$1].signature) }
    }

    func parameters() async throws -> ParameterList { try await fake.parameters() }
    func apply(overrides: [String: ParameterValue]) async throws { try await fake.apply(overrides: overrides) }
    func importMesh(from file: URL, plate: Int?) async throws -> MeshImport { try await fake.importMesh(from: file, plate: plate) }
    func meshOperation(_ operation: MeshOperation) async throws -> MeshOperationResult { try await fake.meshOperation(operation) }
    func trace(_ request: TraceRequest) async throws -> TraceResult { try await fake.trace(request) }
    func place(copies: Int, size: [Double], filaments: Int) async throws -> CopyPlacement {
        try await fake.place(copies: copies, size: size, filaments: filaments)
    }
    func place(_ title: String, copies: Int, size: [Double], filaments: [ProjectFilament], with others: [PlacedWith]) async throws -> BedPlacement {
        try await fake.place(title, copies: copies, size: size, filaments: filaments, with: others)
    }
    func fitTest(around: Double?) async throws -> FitTestBuild { try await fake.fitTest(around: around) }
    func split(cuts: [SplitCut]?, pegs: PegFit) async throws -> SplitLayout { try await fake.split(cuts: cuts, pegs: pegs) }
    func slice(_ request: SliceRequest) async throws -> SliceResult { try await fake.slice(request) }
    func layers(of printFile: URL) async throws -> PrintLayers { try await fake.layers(of: printFile) }
    func help(for name: String) async throws -> String { try await fake.help(for: name) }
    func shutdown() async { await fake.shutdown() }
}

/// Agent sessions written for one test, where no recording does what the test needs. They are
/// played by the same scripted agent as the recordings.
enum Script {
    static func write(_ code: String) -> Step { .file("designs/block/part.py", code) }
    /// Writes any file in the working folder, as an agent's shell command can.
    static func write(_ text: String, to path: String) -> Step { .file(path, text) }
    static let build = Step.step(.tool(.init(name: AgentTools.build.name)))
    static let slice = Step.step(.tool(.init(name: AgentTools.slice.name)))
    static func say(_ text: String) -> Step { .step(.event(.textDelta(text))) }
    static func started(_ id: String) -> Step { .step(.event(.sessionStarted(id: id, model: "scripted"))) }
    static func ended(_ status: TurnStatus = .completed) -> Step { .step(.event(.turnFinished(TurnResult(status: status)))) }

    enum Step {
        case step(ScriptedSession.Step)
        case file(String, String)
    }

    /// A box with these sides, and a hole down the middle if `hole` is given.
    static func block(_ length: Double = 40, _ width: Double = 20, _ height: Double = 10, hole: Double? = nil, extra: String = "") -> String {
        var lines = ["\"\"\"block: a test block.\"\"\"", "LENGTH = \(Words.plain(length))", "WIDTH = \(Words.plain(width))", "HEIGHT = \(Words.plain(height))"]
        if let hole { lines.append("HOLE_DIAMETER = \(Words.plain(hole))") }
        if !extra.isEmpty { lines.append(extra) }
        return lines.joined(separator: "\n") + "\n"
    }

    static func session(_ agent: AgentKind = .claude, turns: [[Step]]) throws -> ScriptedSession {
        let folder = try Fixtures.temporaryFolder("script")
        try FileManager.default.createDirectory(at: folder.appending(component: "files"), withIntermediateDirectories: true)
        var entries: [ScriptedSession.Manifest.TurnEntry] = []
        for (number, steps) in turns.enumerated() {
            var lines: [String] = []
            for (index, step) in steps.enumerated() {
                let recorded: ScriptedSession.Step
                switch step {
                case .step(let step): recorded = step
                case .file(let path, let text):
                    let name = "files/turn-\(number)-\(index).txt"
                    try Data(text.utf8).write(to: folder.appending(path: name))
                    recorded = .write(.init(path: path, from: name))
                }
                lines.append(String(decoding: try JSONEncoder().encode(recorded), as: UTF8.self))
            }
            let file = "turn-\(number).jsonl"
            try Data(lines.joined(separator: "\n").utf8).write(to: folder.appending(component: file))
            entries.append(.init(prompt: "turn \(number)", steps: file))
        }
        let manifest = ScriptedSession.Manifest(agent: agent, recordedWith: "written for a test", description: "", design: "block", turns: entries)
        try JSONEncoder().encode(manifest).write(to: folder.appending(component: ScriptedSession.manifestName))
        return try ScriptedSession(folder: folder)
    }
}

/// Holds whoever waits at it until the test opens it.
actor Gate {
    /// For a stand-in that is to fail once it is let through.
    let fails: Bool
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(fails: Bool = false) { self.fails = fails }

    func wait() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }

    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

/// The first prompt of the recorded block sessions.
let firstPrompt = "Make a block 40 x 20 x 10 mm with a 6 mm hole straight down through the middle."
