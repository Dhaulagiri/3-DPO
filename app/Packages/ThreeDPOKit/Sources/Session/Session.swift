// The life of one design: turns, builds, iterations. Provides `Core.DesignState` and
// `Core.DesignActions`.

import Core
import DesignDocument
import EngineBridge
import Foundation

/// One open design. It owns the `DesignState` its window shows and is the only thing that
/// changes it; the window asks for changes through `DesignActions`, which this implements.
///
/// The design is worked on in a folder outside the document. An agent's turn, a parameter
/// change and going back each end the same way: the code in that folder is built and checked, and
/// the result is recorded in the document as one iteration, which is one undo step. Slicing
/// follows and its figures are added to the iteration when they arrive.
///
/// The parts are in extensions: `Session+Turn` talks to the agent, `Session+Build` builds,
/// slices and records, `Session+Parameters` handles the controls, `Session+Colours`
/// what each body is printed in, `Session+Copies` how many are printed, `Session+PrintWith` what
/// other designs are printed with it, `Session+Split` the pieces an object is cut into, `Session+Quality` the
/// print quality, `Session+FitTest` the small print that tries a fit, `Session+Starter` the
/// ready-made designs, `Session+Selection` the
/// clicked face, `Session+Pins` the pins of a request, `Session+History` going back, previews and
/// undo, `Session+Files` the print file and imported models, and `Session+Mesh` measuring and
/// changing an imported model.
@MainActor
public final class Session: DesignActions {
    public let state: DesignState
    public let package: DesignPackage
    /// What the document saves beside the package so that this design can be picked up again.
    public internal(set) var record: SessionRecord {
        didSet { if record != oldValue { onChange?() } }
    }

    /// Called after every change that the document should save: to the package, undo and redo
    /// included, and to `record`. The document marks itself edited on each call.
    public var onChange: (() -> Void)?
    /// Called with a name for a design that has none yet, taken from its first prompt.
    public var onTitleSuggested: ((String) -> Void)?

    let environment: SessionEnvironment
    /// Private, so that the document is changed only as "changing the document" below allows.
    private let editor: DesignEditor
    let folder: WorkingFolder
    let work = SerialWork()
    var engine: (any Engine)?
    var toolServer: ToolServer?
    private var isStarted = false
    var isPrepared = false
    var isClosed: Bool { work.isClosed }

    // The agent. See Session+Turn.
    var agent: RunningAgent?
    var turn: Turn?

    // The part. See Session+Build.
    /// The last full build of the code in the working folder.
    var built: Built?
    /// The last slice, and the code it was made from.
    var sliced: Sliced?
    /// The pieces of an object that is split. See Session+Split.
    var pieces: Pieces?
    var slicing: Task<Void, Never>?
    /// Reads the layers of the print file. See `readLayers`.
    var layersRead: Task<Void, Never>?
    var sliceError: String?
    /// Counts the changes to what a slice is asked for that leave the code as it is, such as a
    /// colour or the printer. A slice that was started before one of them is not kept.
    var sliceGeneration = 0
    /// The head's part, which is what the window shows unless an earlier iteration is being looked at.
    var current: (mesh: ViewportMesh, size: [Double])?
    var parameterEffects: [ParameterEffect] = []

    // Parameter changes that are not yet an iteration. See Session+Parameters.
    var liveGeneration = 0
    var lastChangedParameter: String?
    var commitTimer: Task<Void, Never>?

    // A body's colour or filament that is not yet saved. See Session+Colours.
    var colourChange: ColourChange?
    var colourTimer: Task<Void, Never>?
    /// Waits to slice another number of copies. See Session+Copies.
    var copiesTimer: Task<Void, Never>?
    /// The filament slots of the imported project that its last slice used, for the part of that
    /// code. See Session+Files.
    var slotsSliced: (hash: String, slots: Set<Int>)?

    // The clicked face. See Session+Selection.
    /// Counts clicks, so that an answer about an earlier click is dropped.
    var selectionAsked = 0

    // Looking at an earlier iteration. See Session+History.
    var selectionBeforePreview: Selection?
    var earlierEngine: (any Engine)?
    var earlierBuild: Task<Void, Never>?
    var earlierBuildsRunning = 0

    // The fit test piece. See Session+FitTest.
    var fitTesting: Task<Void, Never>?
    var fitTestEngine: (any Engine)?
    var madeFitTest: MadeFitTest?

    private var unitsObserver: (any NSObjectProtocol)?

    /// Working folders of the designs that are open. A duplicate carries its original's folder
    /// name, and two open documents must not be worked on in one folder.
    private static var foldersInUse: Set<UUID> = []

    /// The package a new, untitled design starts as.
    public static func newDesign(in environment: SessionEnvironment) -> DesignPackage {
        DesignPackage(code: environment.template.code, printerSettings: environment.template.printerSettings)
    }

    /// - Parameters:
    ///   - record: What the document saved with the package, or `nil` for a new design.
    ///   - undoManager: The document's own. Each iteration becomes one undo step on it.
    public init(package: DesignPackage, record saved: SessionRecord? = nil, undoManager: UndoManager, environment: SessionEnvironment) {
        self.package = package
        self.environment = environment
        var record = saved ?? SessionRecord(designName: environment.designName, models: environment.models())
        if !Self.foldersInUse.insert(record.workingFolder).inserted {
            // An agent's conversation belongs to the folder it began in, so the copy starts its own.
            record.workingFolder = UUID()
            record.agentSessions = [:]
            record.sessionModels = [:]
            Self.foldersInUse.insert(record.workingFolder)
        }
        self.record = record
        let location = environment.workingFolders.appending(component: record.workingFolder.uuidString)
        folder = WorkingFolder(design: DesignLocation(workingFolder: location, name: record.designName))
        editor = DesignEditor(package: package, undoManager: undoManager)
        state = DesignState(agent: record.agent, planIsWaiting: record.planIsWaiting, source: package.sourceAttribution, units: environment.units())

        state.designID = record.workingFolder
        state.chosenModel = record.models[record.agent]
        state.copies = record.copies
        state.split = package.split
        showAdded()
        state.starters = environment.template.starters
        if package.printerSettings == nil { package.setPrinterSettings(environment.template.printerSettings) }
        state.printer = PrinterSettings(toml: printerSettings())
        showSource()
        settleUnfinishedItems()
        sync(.details)
        package.onChange = { [weak self] change in self?.packageChanged(change) }
        unitsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.followUnits() }
        }
    }

    isolated deinit {
        if let unitsObserver { NotificationCenter.default.removeObserver(unitsObserver) }
        // Closing gave the folder up, and the document may have been opened again in it since.
        if !isClosed { Self.foldersInUse.remove(record.workingFolder) }
    }

    // MARK: opening and closing

    /// Makes the working folder and the engine, and builds the current iteration, which a face
    /// cannot be asked about until it has been. Call once, when the document opens.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        work.add { [self] _ in
            await prepare()
            if package.head != nil { await adoptHead(tellingAgent: false) }
        }
    }

    /// Ends the agent, the engine and the tool channel. The working folder stays, so that the
    /// agent's conversation can be picked up when the document is opened again.
    ///
    /// - Parameter removingWorkingFolder: For a document that will not be opened again under
    ///   this record, such as an old version that was only looked at.
    public func close(removingWorkingFolder: Bool = false) async {
        defer {
            if removingWorkingFolder {
                try? FileManager.default.removeItem(at: folder.url)
                try? FileManager.default.removeItem(at: folder.printFolder)
                try? FileManager.default.removeItem(at: earlierFolder)
                try? FileManager.default.removeItem(at: fitTestFolder)
            }
        }
        guard !isClosed else { return }
        work.close()
        // What would have recorded its result does not run any more.
        if turn != nil { abandonTurn() }
        commitTimer?.cancel()
        commitTimer = nil
        colourTimer?.cancel()
        colourTimer = nil
        copiesTimer?.cancel()
        copiesTimer = nil
        slicing?.cancel()
        layersRead?.cancel()
        earlierBuild?.cancel()
        fitTesting?.cancel()
        if let unitsObserver { NotificationCenter.default.removeObserver(unitsObserver) }
        unitsObserver = nil
        Self.foldersInUse.remove(record.workingFolder)
        if let agent {
            self.agent = nil
            await agent.session.close()
        }
        toolServer?.stop()
        await engine?.shutdown()
        await earlierEngine?.shutdown()
        await fitTestEngine?.shutdown()
    }

    /// True while anything is in progress: a turn, a build, a slice, or a change made with a control
    /// that is not yet recorded.
    public var isBusy: Bool {
        state.isTurnRunning || !work.isIdle || commitTimer != nil || colourTimer != nil || copiesTimer != nil || slicing != nil || fitTesting != nil || earlierBuildsRunning > 0
    }

    /// Returns once nothing is in progress.
    public func idle() async {
        while isBusy { try? await Task.sleep(for: .milliseconds(2)) }
    }

    /// Whether Undo and Redo may move the design now. They wait for a turn to end and for a
    /// parameter change to become an iteration, so that an undo never lands in the middle of one.
    /// A value that does not build never becomes an iteration, so it does not hold them up.
    public var allowsUndo: Bool {
        !state.isTurnRunning && commitTimer == nil && colourTimer == nil && work.isIdle && (state.pendingValues.isEmpty || state.failedValue != nil)
    }

    /// The design's name, as the document knows it.
    public func setTitle(_ title: String) {
        if state.title != title { state.title = title }
    }

    /// How the window is arranged, as the app target encoded it, for the document to save.
    public func setWindow(_ window: JSONValue?) {
        record.window = window
    }

    /// Runs inside a job, before anything that needs the working folder or the engine.
    func prepare() async {
        guard !isPrepared else { return }
        do {
            try folder.prepare(code: package.code, printerSettings: printerSettings(), instructions: instructions(), guides: environment.template.guides, sources: sourceFiles())
        } catch {
            fail("The design’s working folder could not be made: \(error.localizedDescription)", status: "The design could not be opened")
            return
        }
        engine = environment.makeEngine(folder.design)
        if let makeToolServer = environment.makeToolServer {
            do {
                toolServer = try makeToolServer(tools)
            } catch {
                fail(error.localizedDescription, status: "The agent’s tools could not be offered")
            }
        }
        isPrepared = true
    }

    /// Where an old iteration is rebuilt to be looked at. See `Session+History`.
    var earlierFolder: URL {
        folder.url.deletingLastPathComponent().appending(component: folder.url.lastPathComponent + "-earlier")
    }

    /// The document's `printer.toml`, as it is. Which Bambu Studio slices is not read from it:
    /// an agent can write that file, so the engine is told by the app.
    func printerSettings() -> String {
        package.printerSettings ?? environment.template.printerSettings
    }

    private func instructions() -> String {
        environment.template.instructions[state.units] ?? environment.template.instructions.values.first ?? ""
    }

    /// The imported model and the traced outlines, where the design's code looks for them.
    func sourceFiles() -> [String: Data] {
        Dictionary(uniqueKeysWithValues: package.sourceFileNames.compactMap { name in
            package.sourceFile(name).map { (ImportedFiles.path(of: name), $0) }
        })
    }

    // MARK: units

    private func followUnits() {
        setUnits(environment.units())
    }

    /// Shows sizes in other units from now on, and tells the agent, whose instructions say which
    /// units the user reads.
    public func setUnits(_ units: DisplayUnits) {
        guard units != state.units, !isClosed else { return }
        state.units = units
        if isPrepared { try? folder.write(instructions: instructions()) }
        // Only an agent that has already read the old instructions needs telling.
        if !record.agentSessions.isEmpty || agent != nil {
            let note = AgentText.units(units)
            record.notesForAgent.removeAll { $0 == AgentText.units(units == .imperial ? .metric : .imperial) }
            if !record.notesForAgent.contains(note) { record.notesForAgent.append(note) }
        }
    }

    // MARK: changing the document

    /// Adds an iteration, as one undo step, for the job the ticket is of.
    ///
    /// - Returns: Whether it was added. It is not if the ticket is no longer current.
    func addIteration(_ iteration: NewIteration, actionName: String?, ticket: SerialWork.Ticket) -> Bool {
        guard ticket.isCurrent else { return false }
        editor.record(iteration, actionName: actionName)
        return true
    }

    /// Goes back to an iteration, as a step on top, for the job the ticket is of.
    ///
    /// - Returns: Whether the design went back. It does not if the ticket is no longer current.
    func restoreIteration(_ iteration: Iteration.ID, ticket: SerialWork.Ticket) -> Bool {
        guard ticket.isCurrent else { return false }
        return editor.restore(iteration) != nil
    }

    /// Puts an old version of the file on top at once, past the jobs that are waiting, whose
    /// tickets are not current any more.
    func addRestoredVersion(_ version: DesignPackage) {
        work.outdateTickets()
        editor.restoreVersion(version)
    }

    /// Makes one undo step of a choice kept beside the code, such as a body's colour. It is no
    /// iteration and leaves the history as it is, so it is not the work of a job and has no ticket.
    func recordChoice<Choice: Sendable>(_ name: String, from: Choice, to: Choice, apply: @escaping @MainActor (Choice) -> Void) {
        editor.recordChoice(name, from: from, to: to, apply: apply)
    }

    // MARK: the document

    private func packageChanged(_ change: DesignPackage.Change) {
        sync(change)
        if change == .headMoved { headMoved() }
        onChange?()
    }

    /// Brings the state in line with the package, which is where history and conversation live.
    private func sync(_ change: DesignPackage.Change) {
        state.transcript = package.transcript
        if change == .transcript { return }
        state.iterations = package.history
        state.head = package.head
        var previews: [Iteration.ID: Data] = [:], darkPreviews: [Iteration.ID: Data] = [:]
        for iteration in package.history {
            previews[iteration.id] = package.preview(of: iteration.id)
            darkPreviews[iteration.id] = package.darkPreview(of: iteration.id)
        }
        state.previews = previews
        state.darkPreviews = darkPreviews
    }

    /// A tool still running or a request still waiting when the document was last saved will
    /// never finish now. Done before the document listens for changes, so that opening a
    /// document does not make it look edited.
    private func settleUnfinishedItems() {
        for var item in package.transcript {
            switch item.kind {
            case .activity(var activity) where activity.state == .running:
                activity.state = .failed
                item.kind = .activity(activity)
            case .permission(var card) where card.state == .pending:
                card.state = .withdrawn
                item.kind = .permission(card)
            default: continue
            }
            package.update(item)
        }
    }

    // MARK: the conversation log

    @discardableResult
    func log(_ kind: TranscriptItem.Kind, pinned: PinnedRequest? = nil) -> TranscriptItem {
        let item = TranscriptItem(kind, pinned: pinned)
        package.append(item)
        return item
    }

    /// Says that something went wrong, in the conversation and in the status line.
    func fail(_ message: String, status: String) {
        log(.error(Words.shortened(message)))
        state.activity = Activity(.failed, status)
    }

    /// Adds something for the agent to be told with the next prompt.
    func tellAgent(_ note: String) {
        if record.notesForAgent.last != note { record.notesForAgent.append(note) }
    }

    /// The status line when nothing is happening.
    func rest() {
        showProjectPrint()
        showFitTest()
        guard !state.isTurnRunning else { return }
        offerPrintFile()
        if state.failedValue != nil {
            state.activity = Activity(.failed, "This value does not build")
        } else if state.buildError != nil {
            state.activity = Activity(.failed, "The part did not build")
        } else if state.isOnlyTooBig {
            state.activity = Activity(.failed, "Too big to print in one piece")
        } else if state.split != nil, state.splitProblem != nil {
            state.activity = Activity(.failed, "The pieces cannot be printed as they are cut")
        } else if state.checksFailed {
            state.activity = Activity(.failed, "Checks failed")
        } else if slicing != nil {
            state.activity = Activity(.slicing, "Slicing for the printer…")
        } else if isProjectChoiceDue {
            state.activity = Activity(.waitingForUser, "Choose how to print this project")
        } else if let copiesProblem {
            state.activity = Activity(.failed, copiesProblem)
        } else if let sliceError {
            state.activity = Activity(.failed, "Slicing failed: \(sliceError.prefix(80))")
        } else if let summary = state.sliceSummary, state.sliceIsCurrent {
            state.activity = Activity(.idle, "Sliced", figures: summary)
        } else {
            state.activity = state.hasPart ? Activity(.idle, "Built") : .idle
        }
    }
}

/// Where an imported model's files sit in the document and in the working folder. The worker
/// writes the combined mesh beside the code and keeps a project under `source/`.
enum ImportedFiles {
    static let mesh = "source.stl"
    static let project = "model.3mf"

    /// Each plate of a project under a name of its own, as the toolkit writes it, so that taking
    /// another plate leaves what earlier iterations load as it was.
    static func mesh(plate: Int?) -> String { (plate ?? 1) == 1 ? mesh : "source-plate-\(plate ?? 1).stl" }

    /// Outlines traced from pictures are kept beside these, under names of their own.
    static func isModel(_ name: String) -> Bool { name == mesh || name == project || name.wholeMatch(of: /source-plate-\d+\.stl/) != nil }

    /// Which plate of a project the code loads: plate 1 is in the file without a plate's number.
    static func plate(loadedBy code: String) -> Int {
        code.firstMatch(of: /source-plate-(\d+)\.stl/).flatMap { Int($0.1) } ?? 1
    }

    /// A stored file's path under the design's folder.
    static func path(of name: String) -> String { name == project ? "source/\(name)" : name }
}
