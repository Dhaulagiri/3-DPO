import AppIntents
import AppKit
import AppUI
import Core
import DesignDocument
import Session
import UniformTypeIdentifiers

/// A design's document as the app runs it: `SessionDocument` with a window.
///
/// The system makes one of these for New, Open, Duplicate and a restored window; `project.yml`
/// names this class for the `.3dpo` type.
final class Document: SessionDocument {
    override class var sharedEnvironment: SessionEnvironment { AppEnvironment.shared.session }

    override func makeWindowControllers() {
        let window = DesignWindowController(state: session.state, actions: session, layout: savedLayout(), links: AppEnvironment.shared.links, files: self)
        // How the window is arranged belongs to the document and is saved with it.
        window.onLayoutChange = { [weak self] layout in self?.session.setWindow(Self.json(layout)) }
        addWindowController(window)
        nameForTheSystem()
        session.start()
        // Back in this window, a design that is printed with this one may have been changed in its own.
        if let shown = window.window {
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: shown, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.session.lookForChangedOriginals() }
            }
        }
    }

    var designWindow: DesignWindowController? { windowControllers.first as? DesignWindowController }

    private func savedLayout() -> WindowLayout {
        guard let saved = session.record.window, let data = try? JSONEncoder().encode(saved),
              let layout = try? JSONDecoder().decode(WindowLayout.self, from: data) else { return WindowLayout() }
        return layout
    }

    /// The session cannot know the window's own type, so it keeps the arrangement as JSON.
    private static func json(_ layout: WindowLayout) -> JSONValue? {
        (try? JSONEncoder().encode(layout)).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    // MARK: Spotlight, and what is on screen

    /// The system sets this from whichever thread saved, renamed or moved the file.
    override var fileURL: URL? {
        didSet {
            Task { @MainActor [weak self] in self?.nameForTheSystem() }
        }
    }

    /// Says which design the window shows, so that "this" means it to Siri and Shortcuts, and
    /// brings its entry in Spotlight up to date.
    private func nameForTheSystem() {
        designWindow?.window?.contentView?.appEntityIdentifier = fileURL.flatMap { try? FileEntityIdentifier.file(url: $0) }
            .map { EntityIdentifier(for: DesignEntity.self, identifier: $0) }
        // A version being looked at in the Versions browser is not one of the user's files, and
        // neither is what the system keeps of a design that was never saved.
        guard let fileURL, !isInViewingMode, autosavedContentsFileURL == nil || autosavedContentsFileURL == fileURL else { return }
        DesignIndex.add(fileURL, DesignSummary(session.package, title: displayName))
    }

    /// The last step of every save, the ones the system makes by itself included.
    override func updateChangeCount(withToken token: Any, for operation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: token, for: operation)
        if [.saveOperation, .saveAsOperation, .autosaveInPlaceOperation, .autosaveAsOperation].contains(operation) { nameForTheSystem() }
    }

    // MARK: taking files out

    /// The system's own Share menu hands the document over without asking whose model it is made
    /// from. The File menu's is `MainMenu.shareItem`, which does.
    override var allowsDocumentSharing: Bool { false }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(exportModel(_:)): session.state.offers(.model)
        case #selector(exportWithoutHistory(_:)): session.state.offers(.designWithoutHistory)
        default: super.validateUserInterfaceItem(item)
        }
    }

    @objc func exportWithoutHistory(_ sender: Any?) {
        export("\(fileName) (No History)", as: [UTType(exportedAs: DocumentType.typeIdentifier)],
               message: "Saves the design as it is now, without its iterations or its conversation.") { document, url in
            try document.exportWithoutHistory(to: url)
        }
    }

    /// Saves the part for a slicer or for another CAD program, as an STL, a 3MF or a STEP file,
    /// which the user chooses in the panel. The 3MF is made from the STL.
    @objc func exportModel(_ sender: Any?) {
        let kinds = [DesignFile.model, .cadModel].filter(session.state.offers).map(\.fileExtension)
        let extensions = kinds.flatMap { $0 == DesignFile.model.fileExtension ? [$0, "3mf"] : [$0] }
        export(fileName, as: extensions.compactMap { UTType(filenameExtension: $0) }, message: "Saves the part as it is now.") { document, url in
            let kind = url.pathExtension.lowercased()
            let made = try document.makeFile(["step", "stp"].contains(kind) ? .cadModel : .model)
            defer { try? FileManager.default.removeItem(at: made.deletingLastPathComponent()) }
            let data = try Data(contentsOf: made)
            try (kind == "3mf" ? ThreeMF.file(fromSTL: data) : data).write(to: url, options: .atomic)
        }
    }

    private func export(_ name: String, as types: [UTType], message: String, write: @escaping @MainActor (Document, URL) throws -> Void) {
        guard let window = windowForSheet else { return }
        // A design made from someone else's model may not be the user's to share.
        SharingWarning.confirm(.export, of: session.state, over: window) { [weak self] in
            let panel = NSSavePanel()
            panel.allowedContentTypes = types
            panel.showsContentTypes = types.count > 1
            panel.nameFieldStringValue = name
            panel.message = message
            panel.prompt = "Export"
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url, let self else { return }
                do {
                    try write(self, url)
                } catch {
                    self.presentError(error)
                }
            }
        }
    }
}
