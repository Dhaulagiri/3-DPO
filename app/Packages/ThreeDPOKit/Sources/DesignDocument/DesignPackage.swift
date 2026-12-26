import Core
import CryptoKit
import Foundation

/// One design's document: its code, its conversation and its whole history, read from and
/// written to a `.3dpo` file package laid out as `PackageLayout` describes.
///
/// History is append-only. Undo moves the head, going back adds an iteration, and nothing here
/// removes a record. Changes the user can undo go through `DesignEditor`, which adds the undo step.
///
/// The class is not thread-safe. Use it from one actor, in the app the main actor.
public final class DesignPackage {
    /// The current code: the head iteration's, or the starting code before the first iteration.
    public internal(set) var code: String
    /// Every iteration, oldest first.
    public internal(set) var history: [Iteration] = []
    /// The iteration the design is at. `nil` before the first, or when every one has been undone.
    public internal(set) var head: Iteration.ID?
    /// The conversation log. Items are added and brought up to date, never removed, so an
    /// item's index is stable and `Iteration.turn` can refer to it.
    public internal(set) var transcript: [TranscriptItem] = []
    /// The text of `printer.toml`: the printer this design is sliced for.
    public internal(set) var printerSettings: String?
    /// Credit for the imported model in `source/`.
    public internal(set) var sourceAttribution: SourceAttribution?

    /// Called after every change, whoever made it, undo and redo included. The document should
    /// mark itself edited on each call. The undo manager alone is not enough: undoing the only
    /// unsaved change looks to it like nothing to save, but the log and the history have grown.
    public var onChange: ((Change) -> Void)?

    public enum Change: Equatable, Sendable {
        case iterationAdded(Iteration.ID)
        /// Undo or redo moved the head, changing `code` with it.
        case headMoved
        case transcript
        /// A pin, results attached to an iteration, the printer settings or the source model.
        case details
    }

    var codeByHash: [String: Data] = [:]
    var previews: [Iteration.ID: Data] = [:]
    var darkPreviews: [Iteration.ID: Data] = [:]
    var sourceData: [String: Data] = [:]
    /// The designs printed with this one, in the order they were added.
    public internal(set) var added: [AddedDesign] = []
    /// What is kept of each, by file name. One that was taken off the print stays here while the
    /// document is open, so that undoing brings it back, and is not written.
    var addedData: [AddedDesign.ID: [String: Data]] = [:]
    /// Where the object is cut into pieces to be printed, if it is.
    public internal(set) var split: SplitChoice?
    /// Kept as wrappers so that opening a document does not read its meshes.
    var cache: [Iteration.ID: [String: FileWrapper]] = [:]
    /// The tree that was last read or written, edited in place by `fileWrapper()`.
    var tree: FileWrapper?
    var quickLook: (heic: Data, png: Data)?

    /// A new, unsaved design. `code` is what the design starts from before its first iteration.
    public init(code: String = "", printerSettings: String? = nil) {
        self.code = code
        self.printerSettings = printerSettings
    }

    // MARK: looking things up

    public func iteration(_ id: Iteration.ID) -> Iteration? { history.first { $0.id == id } }

    /// An iteration's number as shown to the user, counting from 1.
    public func number(of id: Iteration.ID) -> Int? { history.firstIndex { $0.id == id }.map { $0 + 1 } }

    public func code(of id: Iteration.ID) -> String? {
        iteration(id).flatMap { codeByHash[$0.codeHash] }.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Whether anything has been made in the design: a prompt sent, an iteration recorded or a
    /// model imported. A new design that has none is as it began.
    public var hasWork: Bool {
        !history.isEmpty || sourceAttribution != nil || !sourceData.isEmpty
            || transcript.contains { if case .user = $0.kind { true } else { false } }
    }

    /// The iteration's small picture, as HEIC. A restore shows the picture of what it brought back.
    public func preview(of id: Iteration.ID) -> Data? { previews[resultsOwner(of: id)] }

    /// The same in dark. `nil` for an iteration from before there was one.
    public func darkPreview(of id: Iteration.ID) -> Data? { darkPreviews[resultsOwner(of: id)] }

    /// One generated file, by its name in `PackageLayout.Cached`. `nil` once it has been
    /// evicted; it can then be rebuilt from the iteration's code.
    public func cachedFile(_ name: String, of id: Iteration.ID) -> Data? {
        cache[resultsOwner(of: id)]?[name]?.fileContents
    }

    /// The iteration and its ancestors, newest first: the line of work that led to it.
    public func lineage(of id: Iteration.ID) -> [Iteration.ID] {
        let parents = Dictionary(history.map { ($0.id, $0.parent) }, uniquingKeysWith: { first, _ in first })
        var line: [Iteration.ID] = []
        var seen: Set<Iteration.ID> = []
        var next: Iteration.ID? = id
        while let id = next, let parent = parents[id], seen.insert(id).inserted {
            line.append(id)
            next = parent
        }
        return line
    }

    /// What "go back one" should restore. After a restore this is the iteration before the one
    /// that was brought back, so that going back repeatedly keeps going back.
    public var iterationBeforeHead: Iteration.ID? {
        head.flatMap { iteration(resultsOwner(of: $0))?.parent }
    }

    public func compare(_ a: Iteration.ID, _ b: Iteration.ID) -> Comparison? {
        guard let from = iteration(a), let to = iteration(b), let fromCode = code(of: a), let toCode = code(of: b) else { return nil }
        return Comparison(from: from, to: to, fromCode: fromCode, toCode: toCode)
    }

    // MARK: the conversation

    /// Appends to the log. Dates are kept to whole seconds, as the file stores them.
    public func append(_ items: TranscriptItem...) {
        log(items)
        onChange?(.transcript)
    }

    /// Brings an item already in the log up to date: text still streaming in, a tool that
    /// finished, a permission that was answered. Returns false if the log has no such item.
    @discardableResult
    public func update(_ item: TranscriptItem) -> Bool {
        guard let index = transcript.lastIndex(where: { $0.id == item.id }) else { return false }
        transcript[index] = item.toWholeSeconds
        onChange?(.transcript)
        return true
    }

    func log(_ items: [TranscriptItem]) { transcript += items.map(\.toWholeSeconds) }

    // MARK: iterations

    /// Adds an iteration on top of the head and makes it the head. Any iteration the user had
    /// undone is no longer reachable by redo from here on, so it is marked `undone`.
    func commit(_ new: NewIteration, restoredFrom: Iteration.ID? = nil) -> Iteration {
        let data = Data(new.code.utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let turn = new.kind == .agent
            ? transcript.lastIndex { if case .user = $0.kind { true } else { false } }
            : nil
        let record = Iteration(
            parent: head, kind: new.kind, agent: new.agent, date: new.date, summary: new.summary, codeHash: hash,
            parameters: new.parameters, metrics: new.metrics, restoredFrom: restoredFrom, turn: turn)
        history.append(record)
        head = record.id
        code = new.code
        codeByHash[hash] = data
        store(preview: new.preview, cachedFiles: new.cachedFiles, for: record.id)

        let line = Set(lineage(of: record.id))
        for index in history.indices where !line.contains(history[index].id) { history[index].undone = true }
        log([TranscriptItem(date: new.date, .iteration(record.id))])
        evictCache()
        onChange?(.iterationAdded(record.id))
        return record
    }

    /// Adds results that arrived after the iteration was recorded, such as a slice, or that were
    /// built again after its cache was evicted. What is `nil` is left as it was; `cachedFiles`
    /// replaces the iteration's whole set.
    public func attach(
        metrics: IterationMetrics? = nil, preview: PreviewImage? = nil, cachedFiles: [String: Data]? = nil,
        to id: Iteration.ID
    ) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        if let metrics { history[index].metrics = metrics }
        store(preview: preview, cachedFiles: cachedFiles ?? [:], for: id)
        onChange?(.details)
    }

    public func setKept(_ kept: Bool, for id: Iteration.ID) {
        guard let index = history.firstIndex(where: { $0.id == id }), history[index].kept != kept else { return }
        history[index].kept = kept
        onChange?(.details)
    }

    /// Drops the generated files of every iteration but the newest ten, the head and the kept
    /// ones. Runs by itself when an iteration is added and when the document is saved.
    public func evictCache() {
        let kept = history.suffix(PackageLayout.recentIterationsCached).map(\.id)
            + history.filter(\.kept).map(\.id) + [head].compactMap(\.self)
        let owners = Set(kept.map(resultsOwner))
        cache = cache.filter { owners.contains($0.key) }
    }

    func moveHead(to id: Iteration.ID?, code: String, note: String) {
        head = id
        self.code = code
        log([TranscriptItem(.note(note))])
        onChange?(.headMoved)
    }

    private func store(preview: PreviewImage?, cachedFiles: [String: Data], for id: Iteration.ID) {
        let owner = resultsOwner(of: id)
        if let preview {
            previews[owner] = preview.heic
            darkPreviews[owner] = preview.dark
        }
        if !cachedFiles.isEmpty {
            cache[owner] = cachedFiles.mapValues { FileWrapper(regularFileWithContents: $0) }
        }
    }

    /// The iteration whose preview and generated files stand for this one. A restore has the
    /// same code as what it restored, so it shares its files instead of copying them.
    func resultsOwner(of id: Iteration.ID) -> Iteration.ID {
        var owner = id
        var seen: Set<Iteration.ID> = [id]
        while let next = iteration(owner)?.restoredFrom, iteration(next) != nil, seen.insert(next).inserted { owner = next }
        return owner
    }

    // MARK: printer and source model

    public func setPrinterSettings(_ toml: String?) {
        printerSettings = toml
        onChange?(.details)
    }

    public func setSourceAttribution(_ attribution: SourceAttribution?) {
        sourceAttribution = attribution
        onChange?(.details)
    }

    // MARK: designs printed with this one

    /// Keeps what is needed to print another design with this one, under the file names of
    /// `AddedDesign.Kept`. It is in the document once `setAdded` lists the design, and what is kept
    /// under one id never changes: a newer copy of the same design gets an id of its own.
    public func keep(_ files: [String: Data], ofAdded id: AddedDesign.ID) {
        if addedData[id] == nil { addedData[id] = files }
    }

    public func setAdded(_ designs: [AddedDesign]) {
        guard added != designs else { return }
        added = designs
        onChange?(.details)
    }

    /// Cuts the object into pieces when it is printed, or prints it in one piece with `nil`. The code
    /// stays the whole object.
    public func setSplit(_ split: SplitChoice?) {
        guard self.split != split else { return }
        self.split = split
        onChange?(.details)
    }

    /// The files kept of an added design, by name. Empty if nothing is.
    public func files(ofAdded id: AddedDesign.ID) -> [String: Data] { addedData[id] ?? [:] }

    /// The names of the files in `source/` that the design's code reads, without the attribution:
    /// an imported model's, and outlines traced from pictures.
    public var sourceFileNames: [String] { sourceData.keys.sorted() }

    public func sourceFile(_ name: String) -> Data? { sourceData[name] }

    /// Stores a file the design's code reads. Older iterations may load it by name, so give a
    /// second one a name of its own: replacing a file changes what those iterations build.
    public func setSourceFile(_ data: Data, named name: String) {
        precondition(name != PackageLayout.sourceAttribution.lastPathComponent, "set the attribution with setSourceAttribution")
        sourceData[name] = data
        tree?.child(PackageLayout.source)?.remove(name)
        onChange?(.details)
    }
}

/// What a finished change hands over to become one iteration.
public struct NewIteration: Sendable {
    public var kind: IterationKind
    /// Which agent made it, when `kind` is `.agent`.
    public var agent: AgentKind?
    /// The prompt for an agent turn, "WIDTH 20 → 24" for a tweak, the file name for an import.
    public var summary: String
    public var code: String
    public var parameters: [String: ParameterValue]
    public var metrics: IterationMetrics?
    public var preview: PreviewImage?
    /// Generated files by their names in `PackageLayout.Cached`.
    public var cachedFiles: [String: Data]
    public var date: Date

    public init(
        kind: IterationKind, agent: AgentKind? = nil, summary: String, code: String,
        parameters: [String: ParameterValue] = [:], metrics: IterationMetrics? = nil, preview: PreviewImage? = nil,
        cachedFiles: [String: Data] = [:], date: Date = .now
    ) {
        self.kind = kind
        self.agent = agent
        self.summary = summary
        self.code = code
        self.parameters = parameters
        self.metrics = metrics
        self.preview = preview
        self.cachedFiles = cachedFiles
        self.date = date
    }
}

extension TranscriptItem {
    fileprivate var toWholeSeconds: TranscriptItem {
        var item = self
        item.date = Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
        return item
    }
}
