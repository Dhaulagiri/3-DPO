import Foundation

// The geometry engine as the rest of the app sees it. EngineBridge implements it over a warm
// Python worker (docs/worker-protocol.md); TestSupport has a fake that needs no Python.

/// Where a design's code and outputs live while it is being worked on. This is the agent's
/// working folder, outside the document package.
public struct DesignLocation: Hashable, Sendable {
    public var workingFolder: URL
    /// The design's folder name under `designs/`.
    public var name: String

    public init(workingFolder: URL, name: String) {
        self.workingFolder = workingFolder
        self.name = name
    }

    public var folder: URL { workingFolder.appending(components: "designs", name) }
    public var script: URL { folder.appending(component: "part.py") }
    public var outputFolder: URL { folder.appending(component: "out") }
}

/// Builds, measures and slices one design. An engine belongs to one design and keeps the last
/// thing it built, which `describeFace`, `describeSpot` and `resolve` refer to. Calls are answered in order.
///
/// A method throws `EngineError` when the engine itself could not do the work. A design that
/// does not build is not an error: it comes back as a result, and the next call works.
public protocol Engine: Sendable {
    var design: DesignLocation { get }

    /// The slider path: rebuild with these values in place of the ones in the code, and return
    /// the mesh. No checks and no files. The code on disk is not changed.
    func liveRebuild(overrides: [String: ParameterValue]) async throws -> LiveRebuild

    /// The toolkit's own build: STEP, STL, every check, the viewport mesh, and the map from each
    /// parameter to the faces it moves.
    func fullBuild(_ options: BuildOptions) async throws -> FullBuild

    /// The editable parameters, read from the code without running it.
    func parameters() async throws -> ParameterList

    /// Writes values into the code's parameter lines.
    func apply(overrides: [String: ParameterValue]) async throws

    /// Describes a clicked face of the last build.
    func describeFace(_ pick: FacePick) async throws -> FaceReference

    /// Describes a spot on a face of the last build, for a pin. `nil` if the point is not on that
    /// face, which means that the part has been built again since it was picked.
    func describeSpot(_ pick: FacePick) async throws -> SpotReference?

    /// Finds a face again in the last build. Returns its index, or `nil` if nothing matches.
    func resolve(_ signature: FaceSignature) async throws -> Int?

    /// Reads a model file the user supplied and makes it this design's source mesh. The file is
    /// untrusted and is only ever read. Of a project with several plates, only the objects on
    /// `plate` come in, or those on the first.
    func importMesh(from file: URL, plate: Int?) async throws -> MeshImport

    /// Measures or changes a mesh design.
    func meshOperation(_ operation: MeshOperation) async throws -> MeshOperationResult

    /// Traces a picture in the working folder into an outline file beside the design's code.
    func trace(_ request: TraceRequest) async throws -> TraceResult

    /// Where copies of an object this size stand on the bed, and how many fit. `slice` puts them in
    /// the same places. `filaments` is how many it is printed in: more than one takes a prime tower.
    func place(copies: Int, size: [Double], filaments: Int) async throws -> CopyPlacement
    /// Where the object and what is printed with it stand on one bed, and whether all of it can be
    /// printed. `title` is what the object is called in a message; `filaments` what it is printed in.
    func place(_ title: String, copies: Int, size: [Double], filaments: [ProjectFilament], with others: [PlacedWith]) async throws -> BedPlacement

    /// Makes the fit test piece that the design's `fit_test.py` describes, checks it and writes it to
    /// `out/fit-test/`. The design's own files stay as they are. A script that does not work is an
    /// `EngineError.requestFailed` with its reason.
    func fitTest(around: Double?) async throws -> FitTestBuild

    /// Cuts the design into pieces that go back together with loose pegs, and lays them out over as many
    /// beds as they take. The design's own files stay as they are. Without `cuts` it chooses the fewest
    /// that make every piece fit the printer. Cuts that cannot be made are an `EngineError.requestFailed`
    /// with the reason; pieces that cannot be printed come back with `SplitLayout.problem`.
    func split(cuts: [SplitCut]?, pegs: PegFit) async throws -> SplitLayout

    func slice(_ request: SliceRequest) async throws -> SliceResult

    /// What a sliced file prints, layer by layer. It holds up neither a build nor a slice, and
    /// cancelling it stops it.
    func layers(of printFile: URL) async throws -> PrintLayers

    /// Python `help()` text for a build123d name, for the agent's help tool.
    func help(for name: String) async throws -> String

    /// Stops the worker. The engine is not used again.
    func shutdown() async
}

extension Engine {
    public func importMesh(from file: URL) async throws -> MeshImport { try await importMesh(from: file, plate: nil) }
}

public enum EngineError: Error, Equatable, Sendable {
    /// The worker process died or could not start. `detail` is the end of what it printed.
    case workerStopped(detail: String)
    /// The worker answered, but with an error for this request.
    case requestFailed(message: String)
    /// The worker's answer was not what the protocol says.
    case invalidReply(String)
    /// Something the engine needs is not installed where it looked.
    case missing(ExternalTool, lookedIn: String)
    case sliceFailed(message: String)
}

// MARK: building

public struct BuildOptions: Hashable, Sendable {
    /// Also draw the four-view `out/preview.png` that the agent looks at.
    public var renderPreview: Bool
    /// The user has changed parameters since the agent last wrote the code. A size or volume
    /// expectation written as fixed numbers is then reported `stale`, not `fail`.
    public var tweaked: Bool
    /// The imported project the part is to be sliced from as its designer set it up. Its supports,
    /// not the design's own, then decide whether an overhang is held up.
    public var designersProject: URL?

    public init(renderPreview: Bool = false, tweaked: Bool = false, designersProject: URL? = nil) {
        self.renderPreview = renderPreview
        self.tweaked = tweaked
        self.designersProject = designersProject
    }
}

/// Why a design did not build: the exception its code raised, or a value that makes no solid.
public struct BuildFailure: Hashable, Sendable {
    public var message: String
    public var trace: String?

    public init(message: String, trace: String? = nil) {
        self.message = message
        self.trace = trace
    }
}

public enum LiveRebuild: Sendable {
    case built(LiveMesh)
    /// The caller keeps the last good mesh on screen.
    case doesNotBuild(BuildFailure)
}

public struct LiveMesh: Sendable {
    public var mesh: ViewportMesh
    /// Bounding box in millimetres: x, y, z.
    public var size: [Double]
    /// How long the worker took, for the 100 ms budget.
    public var seconds: Double
    /// The bodies of a design in several colours, in the order of the mesh's own. Otherwise empty.
    public var bodies: [DesignBody]
    /// What the part is to be printed in, by slot. One filament has no colour.
    public var filaments: [ProjectFilament]
    /// What the colours will cost. `nil` for one filament.
    public var colourCost: ColourCost?

    public init(mesh: ViewportMesh, size: [Double], seconds: Double, bodies: [DesignBody] = [], filaments: [ProjectFilament] = [], colourCost: ColourCost? = nil) {
        self.mesh = mesh
        self.size = size
        self.seconds = seconds
        self.bodies = bodies
        self.filaments = filaments
        self.colourCost = colourCost
    }
}

public enum FullBuild: Sendable {
    /// Built. Its checks may still have failed: see `BuildReport.checksFailed`.
    case built(BuildReport)
    case failed(BuildFailure)
}

public struct BuildReport: Sendable {
    public var size: [Double]
    /// Cubic millimetres.
    public var volume: Double
    public var triangles: Int
    public var checks: [Check]
    public var mesh: ViewportMesh
    /// `out/part.stl`, which is what gets sliced.
    public var stl: URL
    /// `out/part.step`. Mesh designs have none.
    public var step: URL?
    /// `out/preview.png`, when it was asked for.
    public var preview: URL?
    /// Which faces of this build each parameter moves. Face indices are for this build only.
    public var parameterEffects: [ParameterEffect]
    /// Every face in words, in the mesh's own order. Empty for a mesh design, which has none.
    public var faces: [NamedFace]
    /// The bodies of a design in several colours, in the order of the mesh's own. Otherwise empty.
    public var bodies: [DesignBody]
    /// What the part is to be printed in, by slot. One filament has no colour.
    public var filaments: [ProjectFilament]
    /// What the colours will cost. `nil` for one filament.
    public var colourCost: ColourCost?
    /// What each print quality comes to on the design's printer.
    public var qualities: [QualityOffer]

    public init(
        size: [Double], volume: Double, triangles: Int, checks: [Check], mesh: ViewportMesh, stl: URL,
        step: URL? = nil, preview: URL? = nil, parameterEffects: [ParameterEffect] = [], faces: [NamedFace] = [],
        bodies: [DesignBody] = [], filaments: [ProjectFilament] = [], colourCost: ColourCost? = nil, qualities: [QualityOffer] = []
    ) {
        self.size = size
        self.volume = volume
        self.triangles = triangles
        self.checks = checks
        self.mesh = mesh
        self.stl = stl
        self.step = step
        self.preview = preview
        self.parameterEffects = parameterEffects
        self.faces = faces
        self.bodies = bodies
        self.filaments = filaments
        self.colourCost = colourCost
        self.qualities = qualities
    }

    public var checksFailed: Bool { checks.contains { $0.status == .fail } }
}

/// One face of the part in the toolkit's words, for choosing it without pointing at it.
public struct NamedFace: Codable, Hashable, Sendable {
    /// What a click on the face is answered with: "Cylindrical face, ⌀4.20 mm hole". Many faces
    /// of a part can have the same one.
    public var label: String
    /// Where it is and how big: "center of area (-6.9, 0.0, 0.29) mm; area 7.7 mm2".
    public var place: String

    public init(label: String, place: String) {
        self.label = label
        self.place = place
    }
}

/// What changing one parameter does to the part: format B in the geometry-bridge findings.
public struct ParameterEffect: Codable, Hashable, Sendable {
    public var parameter: String
    /// The faces it moves or resizes, as indices into the build that reported this.
    public var faces: [Int]
    /// How, in words, when the worker can say: "radius +0.05 mm per +0.1".
    public var note: String?

    public init(parameter: String, faces: [Int], note: String? = nil) {
        self.parameter = parameter
        self.faces = faces
        self.note = note
    }
}

public struct ParameterList: Hashable, Sendable {
    public var parameters: [Parameter]
    /// Whether the code's expectation is written over the parameters, so that the size and
    /// volume checks stay meaningful after a tweak.
    public var expectationFollowsParameters: Bool

    public init(parameters: [Parameter], expectationFollowsParameters: Bool = true) {
        self.parameters = parameters
        self.expectationFollowsParameters = expectationFollowsParameters
    }
}

// MARK: model files

/// What reading a model file found.
public struct MeshImport: Sendable {
    public var triangles: Int
    public var size: [Double]
    public var volume: Double
    /// Separate bodies in the combined solid.
    public var bodies: Int
    /// Set when the mesh was not a closed solid and had to be repaired.
    public var repair: MeshRepair?
    /// Title, designer and licence, when the file is a 3MF that carries them.
    public var attribution: SourceAttribution?
    /// The model's description as plain text, with markup and remote images removed.
    public var descriptionText: String?
    /// Plates and filaments, when the file is a sliceable project and not just a mesh.
    public var project: ProjectInfo?
    /// Which plate the part is, counted from 1, when the file has more than one.
    public var plate: Int?
    /// Set when the model was too big for the printer: the percentage it was scaled to so that it fits.
    /// `size` and the rest are of the model as it was.
    public var scaledToFitPercent: Double?

    public init(
        triangles: Int, size: [Double], volume: Double, bodies: Int = 1, repair: MeshRepair? = nil,
        attribution: SourceAttribution? = nil, descriptionText: String? = nil, project: ProjectInfo? = nil, plate: Int? = nil,
        scaledToFitPercent: Double? = nil
    ) {
        self.triangles = triangles
        self.size = size
        self.volume = volume
        self.bodies = bodies
        self.repair = repair
        self.attribution = attribution
        self.descriptionText = descriptionText
        self.project = project
        self.plate = plate
        self.scaledToFitPercent = scaledToFitPercent
    }
}

/// A repair is judged by what it did to the volume, never by the repair tool saying it worked.
public struct MeshRepair: Codable, Hashable, Sendable {
    /// Volume after the repair as a percentage change from before.
    public var volumeChangePercent: Double
    /// False when the change was too large to trust; the import is then refused.
    public var accepted: Bool

    public init(volumeChangePercent: Double, accepted: Bool) {
        self.volumeChangePercent = volumeChangePercent
        self.accepted = accepted
    }
}

public struct ProjectInfo: Codable, Hashable, Sendable {
    public var plates: [ProjectPlate]
    public var filaments: [ProjectFilament]
    /// Places where the designer added G-code, a pause or a change of filament at a layer.
    public var layerCommands: Int

    public init(plates: [ProjectPlate], filaments: [ProjectFilament], layerCommands: Int = 0) {
        self.plates = plates
        self.filaments = filaments
        self.layerCommands = layerCommands
    }

    private enum CodingKeys: String, CodingKey {
        case plates, filaments, layerCommands = "layer_commands"
    }
}

public struct ProjectPlate: Codable, Hashable, Sendable {
    /// 1-based, as the slicer counts plates.
    public var index: Int
    public var name: String?
    public var objects: Int

    public init(index: Int, name: String? = nil, objects: Int) {
        self.index = index
        self.name = name
        self.objects = objects
    }
}

/// A filament that an imported project, or a design, is to be printed in.
public struct ProjectFilament: Codable, Hashable, Sendable {
    public var slot: Int
    public var name: String
    public var colour: String?

    public init(slot: Int, name: String, colour: String? = nil) {
        self.slot = slot
        self.name = name
        self.colour = colour
    }
}

public enum MeshOperation: Hashable, Sendable {
    /// Size, volume, flat faces and circular openings. Changes nothing.
    case measure
    /// The one that works for any design, not only an imported model.
    case scale(MeshScale)
    /// A slab under the part's footprint, joined to it.
    case addBase(thickness: Double, margin: Double)
    /// A peg sized to one of the measured openings, less the clearance.
    case fitTo(opening: Int, clearance: Double)
}

public enum MeshScale: Hashable, Sendable {
    case factor(Double)
    /// Scale so that the longest side is this many millimetres.
    case longestSide(Double)
    /// Scale so that one side is this many millimetres. The others follow.
    case side(SizeSide, Double)

    /// How many times as large an object of this size becomes, or `nil` if that cannot be said.
    public func factor(for size: [Double]) -> Double? {
        let factor: Double? = switch self {
        case .factor(let factor): factor
        case .longestSide(let length): size.max().map { length / $0 }
        case .side(let side, let length): size.count == 3 ? length / size[side.index] : nil
        }
        return factor.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }
}

/// One side of an object's bounding box: its width, depth or height.
public enum SizeSide: String, Codable, Hashable, Sendable, CaseIterable {
    case x, y, z

    /// Where it is in a size.
    public var index: Int { Self.allCases.firstIndex(of: self)! }
}

public struct MeshOperationResult: Sendable {
    /// One line for the transcript: "Added a 2 mm base."
    public var summary: String
    /// True when the operation rewrote the design's code, so a full build is due.
    public var changedDesign: Bool
    public var measurement: MeshMeasurement?

    public init(summary: String, changedDesign: Bool, measurement: MeshMeasurement? = nil) {
        self.summary = summary
        self.changedDesign = changedDesign
        self.measurement = measurement
    }
}

// MARK: pictures

/// A picture to trace into outlines, which the design's code reads from a file of its own.
public struct TraceRequest: Hashable, Sendable {
    public enum Size: Hashable, Sendable {
        case width(Double)
        case height(Double)
    }

    /// What is taken as the shape: what is opaque, if the picture has a clear background.
    public enum Transparency: String, Hashable, Sendable, CaseIterable {
        case auto, shape, ignore
    }

    /// Relative to the working folder, such as `./attachments/logo.png`.
    public var picture: String
    /// In millimetres.
    public var size: Size
    /// Between dark and light, 0 to 1. `nil` lets the toolkit find it.
    public var threshold: Double?
    public var invert: Bool
    public var transparency: Transparency

    public init(picture: String, size: Size, threshold: Double? = nil, invert: Bool = false, transparency: Transparency = .auto) {
        self.picture = picture
        self.size = size
        self.threshold = threshold
        self.invert = invert
        self.transparency = transparency
    }
}

public struct TraceResult: Hashable, Sendable {
    /// The outline file's name in the design's folder, such as `logo.outline.json`.
    public var file: String
    /// One line on what was traced, in millimetres.
    public var summary: String

    public init(file: String, summary: String) {
        self.file = file
        self.summary = summary
    }

    /// What an outline file is called. The document keeps every one the agent leaves beside the code.
    public static let fileSuffix = ".outline.json"
}

public struct MeshMeasurement: Codable, Hashable, Sendable {
    public var size: [Double]
    public var volume: Double
    public var triangles: Int
    public var bodies: Int
    /// Area of the flat face the part rests on, in square millimetres.
    public var flatBottomArea: Double
    public var openings: [CircularOpening]

    public init(size: [Double], volume: Double, triangles: Int, bodies: Int, flatBottomArea: Double, openings: [CircularOpening]) {
        self.size = size
        self.volume = volume
        self.triangles = triangles
        self.bodies = bodies
        self.flatBottomArea = flatBottomArea
        self.openings = openings
    }
}

public struct CircularOpening: Codable, Hashable, Sendable {
    /// `x`, `y` or `z`: the direction the opening runs along.
    public var axis: String
    public var centre: [Double]
    public var diameter: Double

    public init(axis: String, centre: [Double], diameter: Double) {
        self.axis = axis
        self.centre = centre
        self.diameter = diameter
    }
}

// MARK: fit test pieces

public struct FitTestBuild: Sendable {
    /// See `FitTest`.
    public var parameter: String
    public var clearances: [Double]
    public var how: String
    public var size: [Double]
    public var checks: [Check]
    public var mesh: ViewportMesh
    /// `out/fit-test/preview.png`.
    public var preview: URL?

    public init(parameter: String, clearances: [Double], how: String, size: [Double], checks: [Check], mesh: ViewportMesh, preview: URL? = nil) {
        self.parameter = parameter
        self.clearances = clearances
        self.how = how
        self.size = size
        self.checks = checks
        self.mesh = mesh
        self.preview = preview
    }
}

// MARK: slicing

public struct SliceRequest: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// The design's last full build, with the printer's own process and filament.
        case design
        /// A 3MF project as its designer set it up, changing only the machine.
        case project(URL)
        /// The design's last fit test piece, into a print file of its own.
        case fitTest
        /// One bed of the pieces that `Engine.split` last made, counting from 1, into a print file of its own.
        case bed(Int)
    }

    public var source: Source
    /// Which plate of a project to slice. `nil` means the first.
    public var plate: Int?
    /// For a project: which of the user's filaments stands in for each slot.
    public var filamentForSlot: [Int: String]
    /// For a project: the colour, `#RRGGBB`, each slot is printed in instead of the designer's.
    public var colourForSlot: [Int: String]
    /// How many of the design to print at once. A project is sliced in one copy.
    public var copies: Int
    /// What else is printed in the same file. A project is sliced by itself.
    public var others: [SlicedWith]
    /// What the design is called in a message about what does not fit, and in the print file.
    public var title: String?

    public init(
        source: Source = .design, plate: Int? = nil, filamentForSlot: [Int: String] = [:], colourForSlot: [Int: String] = [:], copies: Int = 1,
        others: [SlicedWith] = [], title: String? = nil
    ) {
        self.others = others
        self.title = title
        self.source = source
        self.plate = plate
        self.filamentForSlot = filamentForSlot
        self.colourForSlot = colourForSlot
        self.copies = copies
    }
}

/// Where the copies of a design stand on the bed.
public struct CopyPlacement: Hashable, Sendable {
    /// The most copies that can be asked for, as the toolkit has it.
    public static let most = 200

    /// How many copies fit on the bed.
    public var fits: Int
    /// How far each copy stands from the first, in millimetres along x and y. The first is the
    /// design where it is modeled. When they do not all fit there are only as many as do.
    public var offsets: [SIMD2<Float>]

    public init(fits: Int, offsets: [SIMD2<Float>]) {
        self.fits = fits
        self.offsets = offsets
    }
}

public struct SliceResult: Hashable, Sendable {
    public var summary: SliceSummary
    /// The `.gcode.3mf` the slicer wrote.
    public var file: URL

    public init(summary: SliceSummary, file: URL) {
        self.summary = summary
        self.file = file
    }
}

// MARK: what the app needs installed

public enum ExternalTool: String, Codable, Sendable, CaseIterable {
    case bambuStudio, bambuConnect, python, claude, codex

    public var displayName: String {
        switch self {
        case .bambuStudio: "Bambu Studio"
        case .bambuConnect: "Bambu Connect"
        case .python: "the 3-DPO Python environment"
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }
}

public enum ToolStatus: Hashable, Sendable {
    /// `detail` is a version or an account state, when known: "2.1.352", "logged in".
    case found(at: URL, detail: String?)
    case missing(lookedIn: String)
}

/// What was found on this Mac, for Settings and the first-run check.
public struct EnvironmentReport: Hashable, Sendable {
    public var tools: [ExternalTool: ToolStatus]

    public init(tools: [ExternalTool: ToolStatus] = [:]) {
        self.tools = tools
    }

    public var missing: [ExternalTool] {
        ExternalTool.allCases.filter {
            if case .missing = tools[$0] { true } else { false }
        }
    }
}
