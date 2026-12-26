import Foundation
import Observation

/// Everything one design's window shows. `Session` owns an instance and is the only thing that
/// changes it; views read it, and tests fill one in by hand as a fixture. Views ask for changes
/// through `DesignActions` and never set these properties themselves.
@MainActor @Observable
public final class DesignState {
    /// Stays the same when the design is closed and opened again. What the app remembers about the
    /// design outside its document is kept under it.
    @ObservationIgnored public var designID = UUID()
    /// The design's name, as the window title shows it.
    public var title: String

    // MARK: history

    /// Every iteration, oldest first. An iteration's number on screen is its position here plus one.
    public var iterations: [Iteration]
    /// The iteration the design is at. Undo and redo move it without adding an iteration.
    public var head: Iteration.ID?
    /// An older iteration being looked at in the 3D view without making it current.
    public var previewing: Iteration.ID?
    /// A small picture of each iteration (HEIC or PNG data), for the sidebar and the badges.
    public var previews: [Iteration.ID: Data]
    /// The same in dark, for the iterations that have one.
    public var darkPreviews: [Iteration.ID: Data] = [:]

    // MARK: conversation

    public var transcript: [TranscriptItem]
    /// The agent the next prompt goes to.
    public var agent: AgentKind
    /// The model the running session reported, for display.
    public var agentModel: String?
    /// The model the person chose for this design and agent, or `nil` for the agent's default.
    /// Saved with the document.
    public var chosenModel: String?
    /// The chosen model, once the agent has said it cannot use it, until something else is chosen
    /// or sent.
    public var rejectedModel: String?
    public var isTurnRunning: Bool
    /// How long the turn in progress has taken. `nil` when there is none.
    public var turnClock: WorkClock?
    /// True once the agent has answered a prompt sent in plan mode and has changed nothing: the
    /// plan is waiting for the user to say go ahead. Saved with the document.
    public var planIsWaiting: Bool
    /// The last prompt with pins that did not reach the agent. The conversation says why.
    public var returnedPrompt: ReturnedPrompt?

    // MARK: the part

    /// The ready-made designs offered while there is no part.
    public var starters: [StarterDesign] = []
    /// The mesh on screen: the head's, a live rebuild's, or the previewed iteration's.
    public var mesh: ViewportMesh?
    /// The last mesh the 3D view is to show whole as it appears, rather than from where the camera
    /// is: an imported model, or one scaled or fitted to an opening. Set only once such a change has
    /// been built, so one that is refused or fails moves nothing.
    public var meshShownWhole: ViewportMesh?
    /// The faces of the current part in words, as the last build that worked named them. Empty for
    /// an imported model, and an earlier iteration being looked at does not change them.
    public var faces: [NamedFace]
    /// The bodies of a design in several colours, as the last build that worked had them. Empty for a
    /// part in one filament. `mesh.bodies` are those on screen, which may be an earlier iteration's.
    public var bodies: [DesignBody]
    /// What the colours of the part will cost, before a slice says. `nil` for a part in one filament.
    public var colourCost: ColourCost?
    /// Bounding box of the part in millimetres: x, y, z.
    public var size: [Double]?
    public var parameters: [Parameter]
    /// Values the user has set that are not yet an iteration. A control shows this value in
    /// place of the parameter's own.
    public var pendingValues: [String: ParameterValue]
    /// The value that did not build, if the last change was one. The part on screen is the last
    /// good one.
    public var failedValue: FailedValue?
    public var checks: [Check]
    /// The error from a build that failed outright, as opposed to a check that failed.
    public var buildError: String?
    public var sliceSummary: SliceSummary?
    /// False while the figures belong to an earlier state of the part and a new slice is due.
    public var sliceIsCurrent: Bool
    public var selection: Selection?
    /// The names of the parameters that move or resize the selected face, as the last full build
    /// worked them out. Empty when nothing is selected or no parameter moves it.
    public var selectionParameters: [String]
    /// Where an imported model came from. `nil` for a design that started from a prompt.
    public var source: SourceAttribution?
    /// What the source's licence allows. `nil` when there is no source.
    public var sourceTerms: LicenceTerms?
    /// Set while the part is an imported project as it came, which can be printed with its
    /// designer's settings or with the app's.
    public var projectPrint: ProjectPrint?
    /// Set for an imported project with more than one plate: the part is one of them.
    public var plateChoice: PlateChoice?
    /// The filament slots the part is printed in while it is an imported project printed with its
    /// designer's settings, with what the user chose for each. Empty otherwise.
    public var projectSlots: [ProjectSlot] = []
    /// The last measurement of an imported model. `nil` once the part has changed since.
    public var measurement: MeshMeasurement?
    /// Why the object was not resized, if the last attempt to resize it was refused.
    public var resizeProblem: String?

    /// What the design is sliced for. `nil` if its `printer.toml` lacks something, which a design
    /// from an older app's may.
    public var printer: PrinterSettings?

    /// What each print quality comes to on the design's printer, as the last build that worked said.
    /// Empty until there has been one.
    public var qualities: [QualityOffer] = []

    /// How many of the design are printed at once. Everything else here is about one of them, except
    /// what the slicer reported.
    public var copies = 1
    /// Where they stand on the bed, for the part as it is now. `nil` for one copy, and until it is known.
    public var placement: CopyPlacement?

    /// The other designs printed on the same bed, in the order they were added. This design is not
    /// among them, and they are not edited here.
    public var added: [AddedDesign] = []
    /// What the 3D view draws of each.
    public var addedMeshes: [AddedDesign.ID: ViewportMesh] = [:]
    /// Where each of them stands, in the order of `added`. `nil` until it is known.
    public var addedPlacement: [CopyPlacement]?
    /// Why everything on the bed cannot be printed together as it is. Nothing is sliced while it is so.
    public var bedProblem: String?
    /// What the license of each added design's imported model allows, for those made from one.
    public var addedTerms: [AddedDesign.ID: LicenceTerms] = [:]
    /// The added designs whose own documents have changed since they were added.
    public var changedOriginals: Set<AddedDesign.ID> = []
    /// Why the design last asked for was not added to the print.
    public var addProblem: String?
    /// The name of a design that is being added to the print.
    public var adding: String?

    // MARK: split into pieces

    /// Where the object is cut into pieces that print separately, while it is. The design itself stays
    /// whole, and everything else here is about the whole of it.
    public var split: SplitChoice?
    /// The pieces, for the part as it is now. `nil` until they have been made, and while they cannot be.
    public var splitLayout: SplitLayout?
    /// Why the object cannot be cut as it is asked for, or could not be split when that was last asked.
    public var splitProblem: String?
    /// The cuts are being made.
    public var isSplitting = false
    /// The print file of each bed that has been sliced, in order. They come one after the other, and go
    /// together when the part changes. `printFile` is `nil` meanwhile: none of them is the whole object.
    public var bedPrints: [BedPrint] = []
    /// The bed whose print `layers` are of. `nil` for that of `printFile`.
    public var layersBed: Int?

    // MARK: what is happening

    public var activity: Activity
    /// The sliced file of the current part, once it has been sliced as it is. Opening Bambu
    /// Connect with it is a separate click that goes through a `LinkOpener`, and nothing in the app
    /// sends a job to the printer.
    public var printFile: PrintFile?
    /// What `printFile` prints, layer by layer, once it has been asked for. It goes when the print
    /// file does, so that layers are never shown of a design that has changed since.
    public var layers: LayersReading?

    // MARK: the fit test piece

    /// The fit test piece of the design as it is now, once one has been made and sliced.
    public var fitTest: FitTest?
    /// The clearance that the design's `fit_test.py` tries. `nil` until an agent has written one:
    /// before that the app cannot make a test piece by itself.
    public var fitTestParameter: String?
    public var isMakingFitTest = false
    /// Why the last one could not be made.
    public var fitTestProblem: String?

    // MARK: how it is shown

    /// The units sizes are shown and typed in. The numbers in this state are always millimetres.
    public var units: DisplayUnits

    public init(
        title: String = "Untitled",
        iterations: [Iteration] = [],
        head: Iteration.ID? = nil,
        previewing: Iteration.ID? = nil,
        previews: [Iteration.ID: Data] = [:],
        transcript: [TranscriptItem] = [],
        agent: AgentKind = .claude,
        agentModel: String? = nil,
        isTurnRunning: Bool = false,
        planIsWaiting: Bool = false,
        mesh: ViewportMesh? = nil,
        faces: [NamedFace] = [],
        bodies: [DesignBody] = [],
        colourCost: ColourCost? = nil,
        size: [Double]? = nil,
        parameters: [Parameter] = [],
        pendingValues: [String: ParameterValue] = [:],
        failedValue: FailedValue? = nil,
        checks: [Check] = [],
        buildError: String? = nil,
        sliceSummary: SliceSummary? = nil,
        sliceIsCurrent: Bool = false,
        selection: Selection? = nil,
        selectionParameters: [String] = [],
        source: SourceAttribution? = nil,
        sourceTerms: LicenceTerms? = nil,
        projectPrint: ProjectPrint? = nil,
        plateChoice: PlateChoice? = nil,
        measurement: MeshMeasurement? = nil,
        printer: PrinterSettings? = nil,
        activity: Activity = .idle,
        printFile: PrintFile? = nil,
        units: DisplayUnits = .imperial
    ) {
        self.title = title
        self.iterations = iterations
        self.head = head
        self.previewing = previewing
        self.previews = previews
        self.transcript = transcript
        self.agent = agent
        self.agentModel = agentModel
        self.isTurnRunning = isTurnRunning
        self.planIsWaiting = planIsWaiting
        self.mesh = mesh
        self.faces = faces
        self.bodies = bodies
        self.colourCost = colourCost
        self.size = size
        self.parameters = parameters
        self.pendingValues = pendingValues
        self.failedValue = failedValue
        self.checks = checks
        self.buildError = buildError
        self.sliceSummary = sliceSummary
        self.sliceIsCurrent = sliceIsCurrent
        self.selection = selection
        self.selectionParameters = selectionParameters
        self.source = source
        self.sourceTerms = sourceTerms
        self.projectPrint = projectPrint
        self.plateChoice = plateChoice
        self.measurement = measurement
        self.printer = printer
        self.activity = activity
        self.printFile = printFile
        self.units = units
    }

    // MARK: derived

    public var hasPart: Bool { mesh != nil }
    public var headIteration: Iteration? { iterations.first { $0.id == head } }
    public var checksFailed: Bool { checks.contains { $0.status == .fail } }
    /// The object is too big for the printer and nothing else is wrong with it.
    public var isOnlyTooBig: Bool { split == nil && buildError == nil && checks.failOnlyOnSize }
    /// Whether the object can be split into pieces now, or be cut in other places.
    public var canSplit: Bool { hasPart && !parametersLocked && buildError == nil && !isSplitting }
    /// The pieces of the part on screen. None beside an earlier iteration, and none while a value is
    /// being tried, which makes another part.
    public var shownSplit: SplitLayout? { previewing == nil && (pendingValues.isEmpty || failedValue != nil) ? splitLayout : nil }
    /// True for an imported mesh, which has no CAD faces: a click selects a point on its surface.
    public var isPlainMesh: Bool { mesh.map { !$0.isCAD } ?? false }

    /// The words for each face on screen, by its index. Empty while they are not known: for an
    /// imported model, and for an earlier iteration.
    public var shownFaces: [NamedFace] {
        previewing == nil && mesh?.isCAD == true && mesh?.faces.count == faces.count ? faces : []
    }

    /// An imported project is printed as its designer set it up, supports included, so the design's
    /// own choice of them does nothing.
    public var supportsAreTheDesigners: Bool { projectPrint?.choice == .designers }

    /// What a print quality comes to on the design's printer. `nil` until it is known.
    public func offer(of quality: PrintQuality) -> QualityOffer? { qualities.first { $0.quality == quality } }

    /// Parameter controls are locked while the agent works and while an older iteration is
    /// being looked at.
    public var parametersLocked: Bool { isTurnRunning || previewing != nil }

    /// How many copies fit, if that is fewer than are asked for. Nothing is sliced while it is so.
    public var copiesThatFit: Int? {
        guard copies > 1, split == nil, added.isEmpty, let placement, placement.fits < copies else { return nil }
        return placement.fits
    }

    /// Where the copies beside the part on screen stand. None beside an earlier iteration, which is
    /// looked at by itself.
    public var shownCopies: [SIMD2<Float>] {
        copies > 1 && split == nil && previewing == nil ? Array(placement?.offsets.dropFirst() ?? []) : []
    }

    /// Whether one more copy can be added to the print.
    public var canAddCopy: Bool {
        hasPart && split == nil && !parametersLocked && buildError == nil && copies < CopyPlacement.most
            && (added.isEmpty ? placement.map { $0.fits > copies } ?? true : bedProblem == nil)
    }

    /// The added designs where they stand beside the part on screen. None beside an earlier
    /// iteration, which is looked at by itself.
    public var shownOthers: [StandingMesh] {
        guard previewing == nil, split == nil, let addedPlacement, addedPlacement.count == added.count else { return [] }
        return zip(added, addedPlacement).compactMap { design, placement in
            guard let mesh = addedMeshes[design.id], !placement.offsets.isEmpty else { return nil }
            let colours = design.bodies.isEmpty ? [design.colour(ofBody: nil)] : design.bodies.map(\.colour)
            return StandingMesh(mesh: mesh, offsets: placement.offsets, colours: colours)
        }
    }

    /// Whether another design can be added to this one's print now.
    public var canPrintWith: Bool { hasPart && split == nil && !parametersLocked && buildError == nil && adding == nil }

    /// How many objects the print makes: the copies of the design and of everything added.
    public var objectsOnBed: Int { copies + added.map(\.count).reduce(0, +) }

    /// The value a parameter's control shows.
    public func value(of parameter: Parameter) -> ParameterValue {
        pendingValues[parameter.name] ?? parameter.value
    }

    /// The requests whose pins were put on this iteration, oldest first.
    public func requestsPinned(to iteration: Iteration.ID) -> [TranscriptItem] {
        transcript.filter { $0.pinned?.iteration == iteration }
    }

    /// An iteration's number as shown to the user, counting from 1.
    public func number(of iteration: Iteration.ID) -> Int? {
        iterations.firstIndex { $0.id == iteration }.map { $0 + 1 }
    }
}

/// A parameter value that did not build.
public struct FailedValue: Hashable, Sendable {
    public var parameter: String
    public var value: ParameterValue
    /// Why, in the engine's words.
    public var message: String

    public init(parameter: String, value: ParameterValue, message: String) {
        self.parameter = parameter
        self.value = value
        self.message = message
    }
}

/// What the app or the agent is doing right now, for the status line and for accessibility.
public struct Activity: Hashable, Sendable {
    public enum Phase: String, Sendable {
        case idle
        case agentWorking
        /// A permission request is waiting for an answer.
        case waitingForUser
        /// A live rebuild after a parameter change.
        case rebuilding
        case building
        case slicing
        case failed
    }

    public var phase: Phase
    /// The status in words, with no sizes in it: "Claude is writing…", "Sliced".
    public var text: String
    /// The print's figures, when the status is about a slice. They are kept as numbers so that
    /// the line can be written in the user's units.
    public var figures: SliceSummary?

    public init(_ phase: Phase, _ text: String, figures: SliceSummary? = nil) {
        self.phase = phase
        self.text = text
        self.figures = figures
    }

    /// The status line as shown: "Claude is writing…", "Sliced · 49 min · 36.2 g · 39.1 ft".
    public func line(in units: DisplayUnits) -> String {
        figures.map { "\(text) · \($0.figures(in: units))" } ?? text
    }

    public static let idle = Activity(.idle, "Ready")
}

/// A sliced file ready to hand to Bambu Connect.
public struct PrintFile: Hashable, Sendable {
    public var file: URL
    /// The name Bambu Connect shows for the job.
    public var name: String
    public var summary: SliceSummary

    public init(file: URL, name: String, summary: SliceSummary) {
        self.file = file
        self.name = name
        self.summary = summary
    }
}
