import AppKit
import Core
import Viewport

/// Every command the window adds to the standard ones. The menu bar, the toolbar and the context
/// menus are all made from this table, so a command has one name, one symbol, one shortcut and
/// one rule for when it can be used.
enum Command: String, CaseIterable {
    // View
    case toggleSidebar, toggleInspector, showConversation, showDesign
    case zoomIn, zoomOut, zoomToFit, viewTop, viewFront, viewRight, viewIsometric
    case showLayers, nextLayer, previousLayer
    // Part
    case nextFace, previousFace, askAboutThis, clearSelection
    case placePins, pinSelection, nextPin, previousPin, movePin, removePin
    case goBack, restoreShown, returnToCurrent, keepShown
    case resize
    case importModel, printWith, splitIntoPieces, sendToBambuConnect
    // Share, in the File menu
    case shareDesign, shareWithoutHistory, shareModel, shareCADModel, sharePrintFile
    // Agent
    case send, stop, allow, deny, attach, planFirst, goAhead, useClaude, useCodex

    var title: String {
        switch self {
        case .toggleSidebar: "Show Iterations"
        case .toggleInspector: "Show Inspector"
        case .showConversation: "Conversation"
        case .showDesign: "Design"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .zoomToFit: "Zoom to Fit"
        case .viewTop: "Top"
        case .viewFront: "Front"
        case .viewRight: "Right"
        case .viewIsometric: "Isometric"
        case .showLayers: "Show Layers"
        case .nextLayer: "Next Layer"
        case .previousLayer: "Previous Layer"
        case .nextFace: "Select Next Face"
        case .previousFace: "Select Previous Face"
        case .askAboutThis: "Ask About This"
        case .clearSelection: "Clear Selection"
        case .placePins: "Place Pins on the Part"
        case .pinSelection: "Put Pin on Selected Face"
        case .nextPin: "Select Next Pin"
        case .previousPin: "Select Previous Pin"
        case .movePin: "Move Pin"
        case .removePin: "Remove Pin"
        case .goBack: "Go Back One Iteration"
        case .restoreShown: "Restore Shown Iteration"
        case .returnToCurrent: "Return to Current Iteration"
        case .keepShown: "Keep Iteration"
        case .resize: "Resize…"
        case .importModel: "Import Model…"
        case .printWith: "Print with Another Design…"
        case .splitIntoPieces: "Split into Pieces"
        case .sendToBambuConnect: "Send to Bambu Connect"
        case .shareDesign, .shareWithoutHistory, .shareModel, .shareCADModel, .sharePrintFile: "\(sharedFile?.title ?? "")…"
        case .send: "Send"
        case .stop: "Stop"
        case .allow: "Allow Request"
        case .deny: "Deny Request"
        case .attach: "Attach Files…"
        case .planFirst: "Plan First"
        case .goAhead: "Go Ahead with Plan"
        case .useClaude: "Use Claude"
        case .useCodex: "Use Codex"
        }
    }

    var symbol: String? {
        switch self {
        case .toggleSidebar: "sidebar.leading"
        case .toggleInspector: "sidebar.trailing"
        case .zoomIn: "plus.magnifyingglass"
        case .zoomOut: "minus.magnifyingglass"
        case .zoomToFit: "arrow.up.left.and.down.right.magnifyingglass"
        case .askAboutThis: "text.bubble"
        case .placePins: "mappin"
        case .goBack: "arrow.uturn.backward"
        case .sendToBambuConnect: "printer"
        case .stop: "stop.fill"
        case .attach: "paperclip"
        case .importModel: "square.and.arrow.down"
        case .planFirst: "list.bullet.clipboard"
        default: nil
        }
    }

    /// The key and its modifiers. Standard shortcuts are left to the standard commands.
    var shortcut: (key: String, modifiers: NSEvent.ModifierFlags)? {
        switch self {
        case .toggleSidebar: ("s", [.command, .control])
        case .toggleInspector: ("i", [.command, .option])
        case .showConversation: ("1", [.command, .option])
        case .showDesign: ("2", [.command, .option])
        case .zoomIn: ("+", .command)
        case .zoomOut: ("-", .command)
        case .zoomToFit: ("0", .command)
        case .viewTop: ("1", .command)
        case .viewFront: ("2", .command)
        case .viewRight: ("3", .command)
        case .viewIsometric: ("4", .command)
        case .showLayers: ("l", .command)
        case .nextLayer: (Self.arrow(NSUpArrowFunctionKey), [.command, .option])
        case .previousLayer: (Self.arrow(NSDownArrowFunctionKey), [.command, .option])
        case .nextFace: ("]", [.command, .option])
        case .previousFace: ("[", [.command, .option])
        case .askAboutThis: ("a", [.command, .shift])
        case .placePins: ("p", [.command, .shift])
        case .pinSelection: ("p", [.command, .control])
        case .nextPin: ("]", [.command, .control])
        case .previousPin: ("[", [.command, .control])
        case .movePin: ("m", [.command, .control])
        case .removePin: ("\u{8}", [.command, .control])
        case .goBack: ("[", .command)
        case .resize: ("r", [.command, .option])
        case .sendToBambuConnect: ("p", [.command, .option])
        case .send: ("\r", .command)
        case .stop: (".", .command)
        case .allow: ("a", [.command, .control])
        case .deny: ("d", [.command, .control])
        default: nil
        }
    }
}

extension Command {
    private static func arrow(_ key: Int) -> String { String(UnicodeScalar(key)!) }

    static let sharing: [Command] = [.shareDesign, .shareWithoutHistory, .shareModel, .shareCADModel, .sharePrintFile]

    /// The file that a command from the Share menu shares.
    var sharedFile: DesignFile? {
        switch self {
        case .shareDesign: .design
        case .shareWithoutHistory: .designWithoutHistory
        case .shareModel: .model
        case .shareCADModel: .cadModel
        case .sharePrintFile: .printFile
        default: nil
        }
    }
}

extension WindowModel {
    func isEnabled(_ command: Command) -> Bool {
        switch command {
        case .toggleSidebar, .toggleInspector, .showConversation, .showDesign, .attach, .planFirst: true
        case .zoomIn, .zoomOut, .zoomToFit, .viewTop, .viewFront, .viewRight, .viewIsometric: state.hasPart
        case .showLayers: showsLayers || canShowLayers
        case .nextLayer: print.map { shownLayer < $0.layers.count - 1 } ?? false
        case .previousLayer: print != nil && shownLayer > 0
        case .nextFace, .previousFace: state.mesh?.isCAD == true && canPick
        case .askAboutThis, .clearSelection: state.selection != nil
        case .placePins: pins.placing != nil || canAddPin
        case .pinSelection: canPinSelection
        case .nextPin, .previousPin: earlierRequest != nil || !pins.list.isEmpty
        case .movePin: pins.selected != nil && earlierRequest == nil && canPlacePins
        case .removePin: pins.selected != nil && earlierRequest == nil
        case .goBack: !state.isTurnRunning && state.previewing == nil && hasEarlierIteration
        case .restoreShown: state.previewing.map(canRestore) ?? false
        case .returnToCurrent: state.previewing != nil
        case .keepShown: shownIteration != nil
        case .resize: canResize
        case .importModel, .useClaude, .useCodex: !state.isTurnRunning
        case .printWith: state.canPrintWith
        case .splitIntoPieces: state.canSplit && state.split == nil && state.previewing == nil && (!state.checksFailed || state.isOnlyTooBig)
        case .sendToBambuConnect: (printFileToSend != nil || asksWhichBed) && setup.canHandOff
        case .shareDesign, .shareWithoutHistory, .shareModel, .shareCADModel, .sharePrintFile: command.sharedFile.map { sharing.offers($0) } ?? false
        case .send: canSend
        case .stop: state.isTurnRunning
        case .allow, .deny: pendingPermission != nil
        case .goAhead: canGoAhead
        }
    }

    /// The print file of what is on screen. There is none while an earlier iteration is shown, nor
    /// for the whole of an object that is printed on several beds: no one file is all of it.
    var printFileToSend: PrintFile? {
        guard state.previewing == nil else { return nil }
        guard state.split != nil else { return state.printFile }
        return (shownBed ?? (state.splitLayout?.beds == 1 ? 1 : nil)).flatMap(print(ofBed:))
    }

    /// Whether the command shows a tick: a setting that is on, or the chosen one of several.
    func isOn(_ command: Command) -> Bool {
        switch command {
        case .showConversation: layout.inspectorShown && layout.segment == .conversation
        case .showDesign: layout.inspectorShown && layout.segment == .design
        case .planFirst: planFirst
        case .placePins: pins.placing == .new
        case .useClaude: state.agent == .claude
        case .useCodex: state.agent == .codex
        default: false
        }
    }

    /// The command's name now, for the ones that turn something on and off.
    func title(_ command: Command) -> String {
        switch command {
        case .toggleSidebar where layout.sidebarShown: "Hide Iterations"
        case .toggleInspector where layout.inspectorShown: "Hide Inspector"
        case .showLayers where showsLayers: "Show Object"
        case .sendToBambuConnect where asksWhichBed: "Choose a Bed to Send…"
        case .sendToBambuConnect: shownBed.map(sendTitle) ?? command.title
        case .movePin: pins.selected.map { "Move Pin \($0)" } ?? command.title
        case .removePin: pins.selected.map { "Remove Pin \($0)" } ?? command.title
        case .keepShown where shownIteration?.kept == true: "Stop Keeping Iteration"
        default: command.title
        }
    }

    func perform(_ command: Command) {
        switch command {
        case .toggleSidebar: layout.sidebarShown.toggle()
        case .toggleInspector: layout.inspectorShown.toggle()
        case .showConversation: show(.conversation)
        case .showDesign: show(.design)
        case .zoomIn: viewport.zoomIn()
        case .zoomOut: viewport.zoomOut()
        case .zoomToFit: viewport.fit()
        case .viewTop: viewport.show(.top)
        case .viewFront: viewport.show(.front)
        case .viewRight: viewport.show(.right)
        case .viewIsometric: viewport.show(.isometric)
        case .showLayers: showLayers(!showsLayers)
        case .nextLayer: stepLayer(by: 1)
        case .previousLayer: stepLayer(by: -1)
        case .nextFace: viewport.nextFace()
        case .previousFace: viewport.previousFace()
        case .askAboutThis: showConversation(focusingPrompt: true)
        case .clearSelection: actions.selectFace(nil)
        case .placePins: togglePlacing()
        case .pinSelection: pinSelection()
        case .nextPin: stepPin(by: 1)
        case .previousPin: stepPin(by: -1)
        case .movePin: if let selected = pins.selected { movePin(selected) }
        case .removePin: if let selected = pins.selected { removePin(selected) }
        case .goBack: changePart { [actions] in actions.goBack() }
        case .restoreShown: if let id = state.previewing { restore(id) }
        case .returnToCurrent: if let head = state.head { show(head) }
        case .keepShown: if let shown = shownIteration { actions.setKept(!shown.kept, for: shown.id) }
        case .resize: resizing = .x
        case .importModel: chooseModel()
        case .printWith:
            // Where what was added is listed, and where it is said if it could not be.
            show(.design)
            chooseDesignToPrintWith()
        case .splitIntoPieces:
            // Where the cuts are listed.
            show(.design)
            changePart { [actions] in actions.changeSplit(.chooseCuts) }
        case .sendToBambuConnect:
            // Where what happened is said, and where each bed has its own button.
            show(.design)
            if asksWhichBed { layout.openSections = (layout.openSections ?? [:]).merging(["print": true]) { $1 } }
            sendToBambuConnect()
        case .shareDesign, .shareWithoutHistory, .shareModel, .shareCADModel, .sharePrintFile: if let file = command.sharedFile { sharing.share(file) }
        case .send: send()
        case .stop: actions.stop()
        case .allow: if let card = pendingPermission { actions.answer(permission: card.id, with: .allow) }
        case .deny: if let card = pendingPermission { actions.answer(permission: card.id, with: .deny) }
        case .attach:
            showConversation()
            chooseAttachments()
        case .planFirst: planFirst.toggle()
        case .goAhead: goAhead()
        case .useClaude: actions.selectAgent(.claude)
        case .useCodex: actions.selectAgent(.codex)
        }
    }
}
