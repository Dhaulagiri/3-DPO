import AppKit
import Core
import DesignDocument

/// A design as a Mac document: one `.3dpo` package, one `Session`.
///
/// This is everything about the document that can be tested without a window. The app target's
/// subclass adds the window and says which environment a document made by the system gets.
///
/// The document is the only thing that writes into its package. The session works in a folder
/// elsewhere and changes the package in memory; each change marks the document edited, and the
/// system saves it in place. Reading and writing happen on the main thread inside the file
/// access `NSDocument` arranges itself, so nothing here coordinates file access of its own.
@MainActor
open class SessionDocument: NSDocument {
    public let environment: SessionEnvironment
    private var opened: Session?

    /// The environment for a document the system makes: New, Open, Duplicate, a restored window.
    /// The app target's subclass overrides it.
    open class var sharedEnvironment: SessionEnvironment {
        fatalError("\(self) must say which environment its documents work in")
    }

    public init(environment: SessionEnvironment) {
        self.environment = environment
        super.init()
        let undo = SessionUndoManager()
        undo.isAllowed = { [weak self] in self?.opened?.allowsUndo ?? true }
        undoManager = undo
    }

    public override convenience init() {
        self.init(environment: Self.sharedEnvironment)
    }

    /// The design. A document that was not read from a file is a new design.
    public var session: Session {
        if let opened { return opened }
        let session = Session(package: Session.newDesign(in: environment), undoManager: undoManager!, environment: environment)
        adopt(session)
        return session
    }

    private func adopt(_ session: Session) {
        opened = session
        session.onChange = { [weak self] in self?.sessionChanged() }
        session.onTitleSuggested = { [weak self] in self?.name(from: $0) }
        session.setTitle(displayName)
    }

    /// A design that was never saved is not worth saving until something has been made in it, so
    /// closing one that is as it began asks nothing. Until then the window's arrangement and the
    /// like change it without marking it edited.
    private func sessionChanged() {
        guard fileURL != nil || opened?.package.hasWork != false else { return }
        updateChangeCount(.changeDone)
    }

    /// A design that has not been saved under a name takes one from its first prompt. A saved
    /// document keeps the name its file has.
    private func name(from title: String) {
        guard fileURL == nil else { return }
        displayName = title
        session.setTitle(displayName)
        windowControllers.forEach { $0.synchronizeWindowTitleWithDocumentName() }
    }

    // MARK: NSDocument

    open override class var autosavesInPlace: Bool { true }

    /// The system sets this from whichever thread saved, renamed or moved the file.
    open override var fileURL: URL? {
        didSet {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.opened?.setTitle(self.displayName)
            }
        }
    }

    // The system may read and write a document off the main thread, but only one that says it
    // can be (`canConcurrentlyReadDocuments`, `canAsynchronouslyWrite`). This one does not.

    open override nonisolated func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        nonisolated(unsafe) let fileWrapper = fileWrapper
        try MainActor.assumeIsolated {
            let package = try DesignPackage(fileWrapper: fileWrapper)
            let record = fileWrapper.child(PackageLayout.session)?.fileContents
                .flatMap { try? JSONDecoder().decode(SessionRecord.self, from: $0) }
            adopt(Session(package: package, record: record, undoManager: undoManager!, environment: environment))
        }
    }

    open override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        let wrapper = try session.package.fileWrapper()
        let record = try Self.encoder.encode(session.record)
        let stored = wrapper.child(PackageLayout.session)
        if stored?.fileContents != record {
            if let stored { wrapper.removeFileWrapper(stored) }
            wrapper.addRegularFile(withContents: record, preferredFilename: PackageLayout.session)
        }
        return wrapper
    }

    /// Writes the package so that files which have not changed since the last save are linked
    /// from the document as it is on disk, not written again. That needs the wrappers to learn
    /// their new names and to be told where the last save is.
    open override nonisolated func write(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType, originalContentsURL: URL?
    ) throws {
        try MainActor.assumeIsolated {
            try fileWrapper(ofType: typeName).write(to: url, options: [.atomic, .withNameUpdating], originalContentsURL: originalContentsURL)
        }
    }

    /// Going back to an older version of the file, from Revert To or the Versions browser, does
    /// not replace the design with what the file held then: that would drop every iteration made
    /// since. The older state comes back as one more step on top, and the history only grows.
    open override func revert(toContentsOf url: URL, ofType typeName: String) throws {
        guard let opened else { return try super.revert(toContentsOf: url, ofType: typeName) }
        let version = try DesignPackage(fileWrapper: FileWrapper(url: url, options: .immediate))
        opened.restoreVersion(version)
        // The file is the older version now, and the document has one step more than it.
        fileModificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        updateChangeCount(.changeDone)
    }

    /// The system puts the older version in the file's place before it says so, and by then the
    /// shapes of newer iterations can no longer be read. So they are read when the user sets out
    /// to go back: here, and in `revertToSaved`. One that is missed all the same is built again
    /// when it is looked at.
    open override func browseVersions(_ sender: Any?) {
        prepareToRevert()
        super.browseVersions(sender)
    }

    open override func revertToSaved(_ sender: Any?) {
        prepareToRevert()
        super.revertToSaved(sender)
    }

    func prepareToRevert() {
        opened?.package.readCache()
    }

    open override func close() {
        let session = opened
        // A version being looked at in the Versions browser was given a folder of its own.
        let isTemporary = isInViewingMode
        super.close()
        Task { await session?.close(removingWorkingFolder: isTemporary) }
    }

    // MARK: export

    /// Writes the design as it is now to a new document, with no iterations and no conversation:
    /// nothing the user typed to the agent.
    public func exportWithoutHistory(to url: URL) throws {
        try session.package.fileWrapperWithoutHistory().write(to: url, options: .atomic, originalContentsURL: nil)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()
}

/// The document's undo manager. Undo and Redo move the design from one iteration to another,
/// which must not happen while an agent's turn or a parameter change is on its way to becoming
/// one: the menu items are off until it has.
final class SessionUndoManager: UndoManager {
    var isAllowed: @MainActor () -> Bool = { true }

    private var allowed: Bool { MainActor.assumeIsolated { isAllowed() } }

    override var canUndo: Bool { super.canUndo && allowed }
    override var canRedo: Bool { super.canRedo && allowed }

    override func undo() {
        if allowed { super.undo() }
    }

    override func redo() {
        if allowed { super.redo() }
    }
}
