import AppKit
import Core
import UniformTypeIdentifiers

/// How a design's files leave one window: through the system's share menu, saved in a folder, or
/// dragged out.
///
/// All of them ask first when the design is made from a model that may not be the user's to share
/// (`SharingWarning`). Nothing is written before that has been answered.
@MainActor
final class FileSharing {
    private let state: DesignState
    /// The document, which owns the window.
    private weak var files: (any DesignFiles)?
    weak var window: NSWindow?
    /// The model whose warning the user has read and agreed to drag files out all the same.
    private var agreedToDrag: SourceAttribution?
    private var picker: NSSharingServicePicker?

    /// Show the warning, the share menu and the save panel. Tests replace them, as they would stay
    /// on screen.
    var ask: (NSAlert, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void = { _, _ in }
    var present: (URL, NSRect) -> Void = { _, _ in }
    var chooseWhereToSave: (URL, @escaping @MainActor (URL) -> Void) -> Void = { _, _ in }

    init(state: DesignState, files: (any DesignFiles)?) {
        self.state = state
        self.files = files
        ask = { [weak self] alert, answer in
            if let window = self?.window { alert.beginSheetModal(for: window, completionHandler: answer) }
        }
        present = { [weak self] file, place in
            guard let self, let view = window?.contentView else { return }
            let picker = NSSharingServicePicker(items: [file])
            self.picker = picker
            picker.show(relativeTo: place, of: view, preferredEdge: .minY)
        }
        chooseWhereToSave = { [weak self] file, save in
            guard let window = self?.window else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = file.lastPathComponent
            panel.allowedContentTypes = [UTType(filenameExtension: file.pathExtension)].compactMap(\.self)
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let place = panel.url { save(place) }
            }
        }
    }

    /// - Parameter bed: The bed whose print file it is, of an object in pieces. As in the rest here.
    func offers(_ file: DesignFile, bed: Int? = nil) -> Bool {
        guard let bed else { return files != nil && state.offers(file) }
        return files != nil && file == .printFile && state.previewing == nil && state.bedPrints.contains { $0.bed == bed }
    }

    /// Offers the file to the apps and people the system's share menu lists.
    func share(_ file: DesignFile, bed: Int? = nil) {
        guard offers(file, bed: bed) else { return }
        let place = place
        SharingWarning.confirm(.share, of: state, asking: ask) { [self] in
            // After the sheet with the question has gone.
            Task { [self] in
                if let url = make(file, bed: bed) { present(url, place) }
            }
        }
    }

    /// Saves a copy of the file where the user says: what dragging it to the Finder does, for
    /// whoever does not drag.
    func save(_ file: DesignFile, bed: Int? = nil) {
        guard offers(file, bed: bed) else { return }
        SharingWarning.confirm(.export, of: state, asking: ask) { [self] in
            // After the sheet with the question has gone.
            Task { [self] in
                guard let made = make(file, bed: bed) else { return }
                chooseWhereToSave(made) { [self] place in
                    do {
                        try Data(contentsOf: made).write(to: place, options: .atomic)
                    } catch {
                        ask(NSAlert(error: error)) { _ in }
                    }
                }
            }
        }
    }

    /// The file for a drag that has just begun. A question cannot be answered in the middle of a
    /// drag, so where there is one it is asked in place of the drag, and once the user has agreed
    /// this window's files can be dragged.
    func fileToDrag(_ file: DesignFile, bed: Int? = nil) -> URL? {
        guard offers(file, bed: bed) else { return nil }
        if SharingWarning(for: state) != nil, agreedToDrag != state.source {
            SharingWarning.confirm(.drag, of: state, asking: ask) { [self] in agreedToDrag = state.source }
            return nil
        }
        return make(file, bed: bed)
    }

    private func make(_ file: DesignFile, bed: Int? = nil) -> URL? {
        do {
            return try bed.map { try files?.makePrintFile(ofBed: $0) } ?? files?.makeFile(file)
        } catch {
            ask(NSAlert(error: error)) { _ in }
            return nil
        }
    }

    /// Where the share menu points: at what was clicked in the window, or below the toolbar for a
    /// command from the menu bar.
    private var place: NSRect {
        guard let window, let view = window.contentView else { return .zero }
        if let event = NSApp.currentEvent, event.window === window, [.leftMouseUp, .leftMouseDown].contains(event.type) {
            let point = view.convert(event.locationInWindow, from: nil)
            if view.bounds.contains(point) { return NSRect(x: point.x, y: point.y, width: 1, height: 1) }
        }
        let content = view.convert(window.contentLayoutRect, from: nil)
        return NSRect(x: content.midX, y: view.isFlipped ? content.minY : content.maxY - 1, width: 1, height: 1)
    }
}
