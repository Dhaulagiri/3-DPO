import AppKit
import Core
import Observation
import SwiftUI

/// One design's window. A document makes one of these and adds it with `addWindowController`:
///
///     let window = DesignWindowController(state: state, actions: session, layout: savedLayout)
///     window.onLayoutChange = { [weak self] in self?.layout = $0 }
///     addWindowController(window)
///
/// It answers the commands in `MainMenu`. Commands it does not know, such as Save, go on up the
/// responder chain to the document. Undo and Redo are answered by `DesignWindow`.
@MainActor
public final class DesignWindowController: NSWindowController, NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation {
    let model: WindowModel
    let panes: DesignSplitViewController
    /// Told whenever the window's arrangement changes, for the document to remember.
    public var onLayoutChange: ((WindowLayout) -> Void)?
    /// How many iterations there were when the window last looked.
    private var iterationCount: Int
    private var lastLayout: WindowLayout
    private var announcer = Announcer()
    /// Has VoiceOver say something. Tests listen here.
    var announce: (Announcer.Announcement) -> Void = { _ in }

    public init(state: DesignState, actions: any DesignActions, layout: WindowLayout = WindowLayout(), links: (any LinkOpener)? = nil,
                files: (any DesignFiles)? = nil) {
        model = WindowModel(state: state, actions: actions, layout: layout, links: links, files: files)
        panes = DesignSplitViewController(model: model)
        lastLayout = layout
        iterationCount = state.iterations.count
        let window = DesignWindow(contentRect: CGRect(origin: .zero, size: WindowLayout.defaultContentSize),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: true)
        super.init(window: window)
        model.sharing.window = window
        window.contentViewController = panes
        window.contentMinSize = WindowLayout.minimumContentSize
        window.setContentSize(WindowLayout.defaultContentSize)
        window.tabbingMode = .preferred
        // Tab reaches what has come into the window since it opened, too.
        window.autorecalculatesKeyViewLoop = true
        window.toolbarStyle = .unified
        let toolbar = NSToolbar(identifier: "design")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        toolbar.centeredItemIdentifiers = [.activity]
        window.toolbar = toolbar
        window.center()
        announce = { [weak self] in self?.post($0) }
        model.say = { [weak self] in self?.announce(Announcer.Announcement(text: $0)) }
        model.askAboutPins = { [weak window] alert, answer in
            if let window { alert.beginSheetModal(for: window, completionHandler: answer) }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(dressToolbar as () -> Void), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        dressToolbar()
        follow()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The part and the inspector's paper go on up under the toolbar, except for someone who asked
    /// the Mac for less transparency or more contrast: they get the system's own toolbar.
    @objc private func dressToolbar() {
        let system = NSWorkspace.shared
        let isPlain = system.accessibilityDisplayShouldReduceTransparency || system.accessibilityDisplayShouldIncreaseContrast
        dressToolbar(plain: isPlain)
    }

    func dressToolbar(plain: Bool) {
        window?.titlebarAppearsTransparent = !plain
        window?.titlebarSeparatorStyle = plain ? .line : .none
    }

    /// Puts words in the prompt, ready to be changed and sent.
    public func startPrompt(with text: String) { model.startPrompt(with: text) }

    /// The files each new design starts with: every model has its own, as a design holds one, and
    /// the pictures share the last, whose message box is then ready to type in.
    public static func newDesigns(from files: [URL]) -> [[URL]] {
        let pictures = files.filter(WindowModel.isPicture)
        return files.filter(WindowModel.isModel).map { [$0] } + (pictures.isEmpty ? [] : [pictures])
    }

    /// Takes files as if they had been dropped on the part.
    public func take(_ files: [URL]) { model.drop(files) }

    /// Keeps the parts of the window that are not SwiftUI in step with the state.
    private func follow() {
        withObservationTracking { refresh() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    private func refresh() {
        guard let window else { return }
        let state = model.state
        // The first change gives something to go back to, so the list of iterations opens, once.
        if iterationCount == 1, state.iterations.count > 1 { model.layout.sidebarShown = true }
        iterationCount = state.iterations.count
        model.followPins()
        // A document gives its window the title itself.
        if document == nil { window.title = state.title }
        window.subtitle = model.agentLine
        panes.applyLayout()
        // Read here so that a change to any of them comes back through `follow`.
        for command in Command.allCases { _ = (model.isEnabled(command), model.isOn(command)) }
        window.toolbar?.validateVisibleItems()
        announcer.news(in: model).forEach(announce)
        if model.layout != lastLayout {
            lastLayout = model.layout
            onLayoutChange?(model.layout)
        }
    }

    private func post(_ news: Announcer.Announcement) {
        guard let window else { return }
        // Another design's news says whose it is.
        let text = window.isMainWindow ? news.text : "\(window.title): \(news.text)"
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: (news.isUrgent ? NSAccessibilityPriorityLevel.high : .medium).rawValue,
        ])
    }

    // MARK: commands

    @objc func performDesignCommand(_ sender: Any?) {
        guard let command = command(of: sender), model.isEnabled(command) else { return }
        model.perform(command)
    }

    @objc func toggleSidebar(_ sender: Any?) { model.perform(.toggleSidebar) }
    @objc func toggleInspector(_ sender: Any?) { model.perform(.toggleInspector) }

    private func command(of sender: Any?) -> Command? {
        switch sender {
        case let item as NSMenuItem: (item.representedObject as? String).flatMap(Command.init)
        case let item as NSToolbarItem: Command(rawValue: item.itemIdentifier.rawValue)
        default: nil
        }
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let command = command(of: item) else { return true }
        item.title = model.title(command)
        item.state = model.isOn(command) ? .on : .off
        return model.isEnabled(command)
    }

    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let command = command(of: item) else { return true }
        // Which bed it sends, or that it asks.
        if command == .sendToBambuConnect, item.toolTip != model.title(command) { item.toolTip = model.title(command) }
        return model.isEnabled(command)
    }

    // MARK: toolbar

    private static let toolbarCommands: [Command] = [
        .goBack, .zoomToFit, .zoomIn, .zoomOut, .stop, .attach, .importModel, .askAboutThis, .placePins, .sendToBambuConnect,
    ]

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .activity, .flexibleSpace, .init(Command.goBack.rawValue),
         .init(Command.zoomToFit.rawValue), .init(Command.sendToBambuConnect.rawValue), .inspectorTrackingSeparator, .flexibleSpace, .toggleInspector]
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar).filter { $0 != .flexibleSpace }
            + Self.toolbarCommands.map { .init($0.rawValue) }.filter { !toolbarDefaultItemIdentifiers(toolbar).contains($0) }
            + [.standardViews, .share, .flexibleSpace, .space]
    }

    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                        willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if identifier == .activity {
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Status"
            item.view = NSHostingView(rootView: ActivityView(model: model).environment(\.look, model.look))
            item.visibilityPriority = .high
            return item
        }
        if identifier == .standardViews {
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Standard Views"
            item.toolTip = "Look from the top, the front, the right or a corner"
            item.image = NSImage(systemSymbolName: "cube", accessibilityDescription: item.label)
            item.menu = NSMenu()
            item.menu.items = [Command.viewTop, .viewFront, .viewRight, .viewIsometric].map(MainMenu.item)
            return item
        }
        if identifier == .share {
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Share"
            item.toolTip = "Share the design or one of its files"
            item.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: item.label)
            item.menu = MainMenu.shareItem().submenu!
            return item
        }
        guard let command = Command(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = command.title
        item.toolTip = command.title
        item.image = command.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: command.title) }
        item.action = #selector(performDesignCommand(_:))
        item.isBordered = true
        // The window's one prominent action.
        if command == .sendToBambuConnect {
            item.style = .prominent
            item.backgroundTintColor = model.look.colours.ownFill.nsColor
        }
        return item
    }
}

/// Undo and Redo always act on the design, wherever the keyboard is. A plain window asks whatever
/// has the keyboard for its undo manager, and the system's text fields bring their own.
final class DesignWindow: NSWindow {
    // `undoManager` is the document's: the window controller's document gives it to the window.
    @objc func undo(_ sender: Any?) { changePart { [undoManager] in undoManager?.undo() } }
    @objc func redo(_ sender: Any?) { changePart { [undoManager] in undoManager?.redo() } }

    /// The user is asked first if they have pins on the part as it is.
    private func changePart(_ change: @escaping @MainActor () -> Void) {
        if let model = (windowController as? DesignWindowController)?.model { model.changePart(change) } else { change() }
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = undoManager?.undoMenuItemTitle ?? "Undo"
            return undoManager?.canUndo ?? false
        case #selector(redo(_:)):
            item.title = undoManager?.redoMenuItemTitle ?? "Redo"
            return undoManager?.canRedo ?? false
        default: return super.validateMenuItem(item)
        }
    }
}

private extension NSToolbarItem.Identifier {
    static let activity = Self("activity")
    static let standardViews = Self("standardViews")
    static let share = Self("share")
}
