import Foundation

/// The document type. The bundle prefix is a placeholder until the owner supplies a domain.
public enum DocumentType {
    public static let fileExtension = "3dpo"
    public static let typeIdentifier = "io.github.dhaulagiri.3dpo.design"
    public static let typeDescription = "3-DPO Design"
}

/// Where things are inside a `.3dpo` file package. Paths are relative to the package.
///
///     Name.3dpo/
///       Info.json               format version and revision, head iteration    source
///       design/part.py          the current code                               source
///       conversation.jsonl      every transcript item, appended                source
///       history/index.json      one record per iteration                       source
///       history/code/<sha>.py   the code of every iteration, stored once each  source
///       history/previews/<id>.heic   a small picture of every iteration        source
///       history/previews/<id>-dark.heic   the same in dark, where there is one   source
///       printer.toml            the printer this design is sliced for          source
///       Session.json            the agent, its session id, the working folder
///                               and the window's arrangement                   source
///       source/                 an imported model and its attribution          source
///       with/index.json         the designs printed with this one              source
///       with/<id>/              what is kept of each to print it               source
///       cache/<id>/             view.pkvm, part.stl, part.step, report.json    regenerable
///       QuickLook/Preview.png   picture of the head, at a fixed path           regenerable
///
/// Everything outside `cache/` and `QuickLook/` is source. With both deleted, the document
/// still opens with its whole history, and any iteration can be rebuilt from its code. `cache/`
/// keeps full 3D data for the newest ten iterations, the head and kept ones.
public enum PackageLayout {
    /// Raised when the layout changes so that an earlier app must not open it at all. A package
    /// with a higher number is refused, not guessed at.
    public static let formatVersion = 1
    /// Raised whenever a document can come to hold something an earlier app cannot read: a new
    /// case of a saved enum, a field that is not optional, a file that others depend on. A
    /// package with a higher number is opened if it can be. If it cannot, it is said to be from
    /// a newer app and not to be damaged. The first release wrote none, which counts as 1.
    public static let revision = 2

    public static let info = "Info.json"
    public static let designFolder = "design"
    public static let code = "design/part.py"
    public static let conversation = "conversation.jsonl"
    public static let historyIndex = "history/index.json"
    public static let historyCode = "history/code"
    public static let historyPreviews = "history/previews"
    public static let printer = "printer.toml"
    /// What a reopened design needs to carry on where it left off. `DesignDocument` neither reads
    /// nor writes it: the session adds it to the package's file wrapper when the document is saved.
    public static let session = "Session.json"
    public static let source = "source"
    /// The attribution for whatever is in `source/`, as JSON.
    public static let sourceAttribution = "source/attribution.json"
    /// Added after the first version of the layout, which passes over it: the designs printed
    /// with this one, as `[AddedDesign]`.
    public static let addedIndex = "with/index.json"
    /// What is kept of one of them: the files `AddedDesign.Kept` names.
    public static func added(_ id: UUID) -> String { "with/\(id.uuidString)" }
    /// Added after the first version of the layout, which passes over it: where the object is cut into
    /// pieces, as a `SplitChoice`. There is none while it is printed in one piece.
    public static let split = "split.json"
    public static let cache = "cache"
    public static let quickLookPreview = "QuickLook/Preview.png"

    /// File names inside one iteration's `cache/<id>/` folder.
    public enum Cached {
        public static let mesh = "view.pkvm"
        public static let stl = "part.stl"
        public static let step = "part.step"
        public static let report = "report.json"
    }

    /// How many of the newest iterations keep their full 3D data.
    public static let recentIterationsCached = 10

    public static func codeFile(hash: String) -> String { "\(historyCode)/\(hash).py" }
    public static func previewFile(for iteration: Iteration.ID) -> String { "\(historyPreviews)/\(iteration.uuidString).heic" }
    public static let darkSuffix = "-dark"
    /// Added after the first version of the layout, which passes over it: a document without it
    /// shows the other picture in dark too.
    public static func darkPreviewFile(for iteration: Iteration.ID) -> String { "\(historyPreviews)/\(iteration.uuidString)\(darkSuffix).heic" }
    public static func cacheFolder(for iteration: Iteration.ID) -> String { "\(cache)/\(iteration.uuidString)" }
}

/// The operations of the geometry worker: one JSON object per line each way, with a shared `id`.
/// The fields of every request and reply are in `docs/worker-protocol.md`, which is the contract
/// for both the Python side and the Swift side.
public enum WorkerOperation: String, Sendable, CaseIterable {
    case live, full, params, apply, describe, resolve, help, quit
    case slice, place, layers
    case importMesh = "import_mesh"
    case measure, scale
    case addBase = "add_base"
    case fitTo = "fit_to"
    case trace
    case fitTest = "fit_test"
    case split
}
