import AppKit
import Core
import Observation
import UniformTypeIdentifiers
import Viewport

/// One window's own state, and the only route from its views, menus and toolbar to
/// `DesignActions`. What the design is lives in `DesignState`, which is only read here.
@MainActor @Observable
final class WindowModel {
    let state: DesignState
    @ObservationIgnored let actions: any DesignActions
    /// Commands to the 3D view.
    @ObservationIgnored let viewport = ViewportController()
    /// Opens a link in the user's browser when they click it. `nil` opens nothing.
    @ObservationIgnored let links: (any LinkOpener)?
    /// Takes the design's files out of the window.
    @ObservationIgnored let sharing: FileSharing
    /// What was found on this Mac to build with.
    var setup = AppSetup.shared
    /// What came of the last Send to Bambu Connect, for the print file it was pressed for.
    var handOff: (file: PrintFile, outcome: AppSetup.Outcome)?

    /// The note on the last print that is being written, and whether it is one more than there is.
    /// See `Handoff/PrintNoteRows.swift`.
    var printNote = ""
    var writesAnotherPrintNote = false
    /// The answer about the last fit test piece is being changed. See `Handoff/FitTestRows.swift`.
    var answersFitTestAgain = false

    /// What the window looks like.
    let look: Look

    var layout: WindowLayout
    /// The prompt being written.
    var draft = ""
    var attachments: [URL] = []
    /// Plan mode stays on until the user turns it off or tells the agent to go ahead.
    var planFirst = false
    /// What was wrong in each section of the Design segment when the user folded it anyway.
    var foldedProblems: [String: String] = [:]
    /// Raised to ask for the keyboard focus to move to the prompt; lowered when it has.
    var promptWantsFocus = false

    /// The side whose new length is being typed. See `Part/ResizeForm.swift`.
    var resizing: SizeSide?

    /// The bed the person asked to see of an object in pieces. See `Split/WindowSplit.swift`.
    var bedAsked: Int?
    /// The last pieces there were. See `Inspector/NextPrint.swift`.
    var lastPieces: SplitLayout?

    /// The view of the layers of the sliced print. What is done with it is in `Part/WindowLayers.swift`.
    var layers = WindowLayers()

    /// The pins on the part. What is done with them is in `Pins/WindowPins.swift`.
    var pins = WindowPins()
    /// Has VoiceOver say something that was done here and is not in the state.
    @ObservationIgnored var say: (String) -> Void = { _ in }
    /// Shows a question about the pins over the window. A test answers it without a sheet on screen.
    @ObservationIgnored var askAboutPins: (NSAlert, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void = { _, _ in }
    /// What waits for the answer to that question.
    @ObservationIgnored var pendingChange: (@MainActor () -> Void)?

    init(state: DesignState, actions: any DesignActions, layout: WindowLayout, links: (any LinkOpener)? = nil, files: (any DesignFiles)? = nil, look: Look = .standard) {
        self.look = look
        self.state = state
        self.actions = actions
        self.layout = layout
        self.links = links
        sharing = FileSharing(state: state, files: files)
    }

    /// The toolkit's own words, with their sizes in the user's units. Only for showing: the state
    /// keeps the words as they came, and those are what an agent is sent.
    func shown(_ toolkitText: String) -> String { state.units.text(fromToolkit: plain(toolkitText)) }

    /// The same to be read aloud.
    func spoken(_ toolkitText: String) -> String { state.units.spokenText(fromToolkit: plain(toolkitText)) }

    /// The side the standard views and the words for sides take as the front of the part on screen.
    var front: PartSide { state.mesh?.front ?? .usualFront }

    /// "Flat face facing the front" for "Flat face facing -Y", with the words of the standard views.
    private func plain(_ toolkitText: String) -> String {
        let front = front
        let sides = [front.rawValue: "the front", front.back.rawValue: "the back", front.left.rawValue: "the left", front.right.rawValue: "the right", "+Z": "up", "-Z": "down"]
        return toolkitText.replacing(/facing ([+-][XYZ])\b/) { "facing \(sides[String($0.output.1)]!)" }
            // Its checks have names in British spelling, and designs saved earlier have such sentences.
            .replacing("colour", with: "color").replacing("Colour", with: "Color")
    }

    /// "Color changes" for the toolkit's "colour changes".
    func title(of check: Check) -> String {
        let name = plain(check.name)
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// What the window's subtitle says is at work.
    var agentLine: String { state.agent.subtitle(model: state.agentModel) }

    /// The slicer's warning, unless it is about what hangs in the air: the app says so itself, in
    /// the next row and with a button that helps.
    func warning(of slice: SliceSummary) -> String {
        unsupportedOverhang != nil && slice.warning.contains("enable support generation") ? "" : slice.warning
    }

    /// What the part on screen has hanging with nothing to hold it up, "2.44 sq in", while turning
    /// supports on would help: its overhang check warns, and supports are off and the user's to choose.
    var unsupportedOverhang: String? { unsupportedOverhang(in: shown) }

    /// - Parameter words: `shown`, or `spoken` to have it read aloud.
    func unsupportedOverhang(in words: (String) -> String) -> String? {
        guard state.previewing == nil, state.buildError == nil, state.printer?.supports == .off, !state.supportsAreTheDesigners,
              let check = state.checks.first(where: { $0.name == "overhangs" && $0.status == .warn }) else { return nil }
        // The check begins with the area: "1575 mm2 overhangs more than 45 degrees; …".
        let detail = words(check.detail)
        return detail.firstRange(of: " overhangs").map { String(detail[..<$0.lowerBound]) } ?? "Part of the model"
    }

    /// Where the design on screen comes from: `nil` once the import has been undone, or the design
    /// has gone back to before it. The document keeps the model and `state.source`, for Redo and
    /// for the warning before sharing, because it still holds the designer's file.
    var source: SourceAttribution? {
        let iterations = Dictionary(state.iterations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard iterations.values.contains(where: { $0.kind == .imported }) else { return state.source }
        var next = state.head, seen: Set<Iteration.ID> = []
        while let id = next, seen.insert(id).inserted, let iteration = iterations[id] {
            if iteration.kind == .imported { return state.source }
            next = iteration.restoredFrom ?? iteration.parent
        }
        return nil
    }

    // MARK: conversation

    /// What the empty prompt says. With a picture attached it asks what the picture is for: a
    /// picture is not sent without words. Notes at pins are words enough.
    var placeholder: String {
        if pins.list.contains(where: { !$0.line.isEmpty }) { return "Anything else? Notes can go alone." }
        let pictures = attachments.filter(Self.isPicture).count
        guard pictures > 0 else { return state.hasPart ? "Ask for a change…" : "Describe a part…" }
        let them = pictures == 1 ? "the picture" : "the pictures"
        return state.hasPart ? "Say what to do with \(them)…" : "Say what to make from \(them)…"
    }

    var canSend: Bool { !state.isTurnRunning && Prompt(draft, pins: pins.list).request != nil }

    func send() {
        guard canSend else { return }
        var prompt = Prompt(draft.trimmingCharacters(in: .whitespacesAndNewlines), attachments: attachments, planFirst: planFirst)
        takePins(into: &prompt)
        // Empty before it goes: one that cannot be sent is put back.
        (draft, attachments) = ("", [])
        actions.send(prompt)
    }

    /// True while a finished plan is waiting for the user to say yes.
    var canGoAhead: Bool { state.planIsWaiting && !state.isTurnRunning }

    func goAhead() {
        guard canGoAhead else { return }
        changePart { [self] in
            planFirst = false
            actions.send(Prompt("Go ahead with this plan."))
        }
    }

    func attach(_ files: [URL]) {
        attachments += files.filter { $0.isFileURL && !attachments.contains($0) }
    }

    func startPrompt(with text: String) {
        draft = text
        showConversation(focusingPrompt: true)
    }

    func showConversation(focusingPrompt: Bool = false) {
        show(.conversation)
        if focusingPrompt { promptWantsFocus = true }
    }

    func show(_ segment: InspectorSegment) {
        layout.segment = segment
        layout.inspectorShown = true
    }

    /// Opens Bambu Connect with the print file, when the user asks for it and at no other time.
    /// Whether it prints is decided there.
    func sendToBambuConnect() {
        if let file = printFileToSend { send(file) }
    }

    /// Only ever from a click on a button or a command that names what is sent.
    func send(_ file: PrintFile) {
        guard setup.canHandOff else { return }
        let outcome = setup.handOff(file)
        handOff = (file, outcome)
        guard outcome == .opened, var print = SentPrint(file.summary, of: state) else { return }
        // One bed of an object in pieces is noted as that.
        if state.split != nil { print.design = file.name }
        setup.printNotes.sent(print, of: state.designID)
        writesAnotherPrintNote = false
    }

    /// The oldest permission request still waiting for an answer.
    var pendingPermission: PermissionCard? {
        for item in state.transcript {
            if case .permission(let card) = item.kind, card.state == .pending { return card }
        }
        return nil
    }

    // MARK: the part

    /// Whether the ready-made designs are on offer: there is no part, and nothing on its way to one
    /// or in the way of one.
    var offersStarters: Bool {
        !state.starters.isEmpty && !state.hasPart && !state.isTurnRunning && state.buildError == nil && setup.whyNothingBuilds == nil
            && ![.building, .waitingForUser].contains(state.activity.phase)
    }

    /// Opens a ready-made design and shows the controls it can be changed with.
    func open(_ starter: StarterDesign) {
        guard offersStarters else { return }
        show(.design)
        actions.openStarter(starter.id)
    }

    /// The selected face or point in a few words. A face can go when the part changes; the
    /// selection stays to say what was pointed at, and nothing about it is sent.
    ///
    /// - Parameter withPiece: Begin with the piece it is on, "Rim · Flat face facing up", in a part in
    ///   several colours.
    func name(of selection: Selection, withPiece: Bool = true) -> String {
        let piece = withPiece ? selection.reference.body.map { "\(Piece.name($0)) · " } : nil
        return (piece ?? "") + shown(selection.reference.label) + (isGone(selection) ? " (no longer on the part)" : "")
    }

    /// The piece the selected face is on. `nil` in a part in one colour.
    func piece(of selection: Selection) -> Piece? {
        selection.reference.body.flatMap { label in pieces.first { $0.label == label } }
    }

    /// "Rim" for a face of the part on screen, by its index. `nil` in a part in one colour.
    func pieceName(ofFace index: Int) -> String? {
        guard let mesh = state.mesh, mesh.faces.indices.contains(index), let body = mesh.faces[index].body, mesh.bodies.indices.contains(body) else { return nil }
        return Piece.name(mesh.bodies[body].label)
    }

    /// The same where there is little room: "Front face", "⌀0.165 in hole". The whole of it is said
    /// aloud, in the help tag and in the Design tab.
    func shortName(of selection: Selection) -> String {
        let label = plain(selection.reference.label)
        let sides = ["the front": "Front face", "the back": "Back face", "the left": "Left face", "the right": "Right face", "up": "Top face", "down": "Bottom face"]
        let words = if label.hasPrefix("Flat face facing "), let side = sides[String(label.dropFirst(17))] { side }
        else if label.hasPrefix("Point") { "Point" }
        else if let size = label.firstRange(of: "⌀") { shown(String(label[size.lowerBound...])) }
        else { shown(String(label.prefix { $0 != "," }).replacing(/\s+facing .*/, with: "")) }
        return words + (isGone(selection) ? ", gone" : "")
    }

    /// The same to be read aloud.
    func spokenName(of selection: Selection) -> String {
        spoken(selection.reference.label) + (selection.reference.body.map { ", on \(Piece.name($0))" } ?? "") + (isGone(selection) ? ", no longer on the part" : "")
    }

    /// The selected face's area in square millimetres. What the reference says of the face is
    /// written for the agent.
    func size(of selection: Selection) -> Double? {
        guard let face = selection.face, let faces = state.mesh?.faces, faces.indices.contains(face), faces[face].type != "mesh" else { return nil }
        return faces[face].area
    }

    private func isGone(_ selection: Selection) -> Bool {
        selection.face == nil && !selection.reference.signature.isPoint
    }

    /// Whether the faces on screen are the design's own. Those of an earlier iteration can be
    /// looked at and not picked, and neither the layers of the print nor its pieces on a bed are of
    /// the design.
    var canPick: Bool { state.previewing == nil && !showsLayers && shownBed == nil }

    /// A click in the 3D view. The Design segment comes forward, because that is where the
    /// selection's details are. This follows the click and not the state, so that a selection
    /// found again after a rebuild does not pull the user out of the conversation.
    func pick(_ pick: FacePick?) {
        guard canPick else { return }
        if pick != nil { layout.segment = .design }
        actions.selectFace(pick)
    }

    /// Asks about a face from its context menu, which leaves the selection alone until then.
    func ask(about pick: FacePick) {
        guard canPick else { return }
        actions.selectFace(pick)
        showConversation(focusingPrompt: true)
    }

    /// Says whether there was a change to make.
    @discardableResult
    func set(_ parameter: Parameter, to value: ParameterValue) -> Bool {
        // A text field reports its value when it loses the focus, changed or not.
        guard !state.parametersLocked, value != state.value(of: parameter) else { return false }
        var isSet = false
        changePart { [actions] in
            actions.setParameter(parameter.name, to: value)
            isSet = true
        }
        return isSet
    }

    /// The diagonal of the part the camera was last fitted to.
    @ObservationIgnored private var fittedDiagonal: Double?

    /// The camera stays put from one part to the next, so that they can be compared, unless the
    /// part would then be lost in the view or run out of it: after a turn, an undo, or a look at
    /// another iteration. While a control is being moved the camera waits for it to stop.
    func partChanged() {
        guard state.hasPart, let size = state.size else { return fittedDiagonal = nil }
        guard state.pendingValues.isEmpty else { return }
        let now = size.map { $0 * $0 }.reduce(0, +).squareRoot()
        // The view fits the first part itself.
        guard let before = fittedDiagonal else { return fittedDiagonal = now }
        guard before > 0, now > 0, !(0.67...1.5).contains(now / before) else { return }
        fittedDiagonal = now
        // Once the view has the part this is about.
        Task { viewport.fit() }
    }

    /// The print qualities the design's printer does not have, with why. Standard is the process chosen
    /// in Settings, and what is wrong with that the slice says.
    var missingQualities: [QualityOffer] { state.qualities.filter { !$0.problem.isEmpty && $0.quality != .standard } }

    /// What can be chosen, and what is chosen now even if the printer does not have it.
    var offeredQualities: [PrintQuality] {
        let missing = missingQualities.map(\.quality)
        return PrintQuality.allCases.filter { $0 == state.printer?.quality || !missing.contains($0) }
    }

    func setQuality(_ quality: PrintQuality) {
        if quality != state.printer?.quality, !state.parametersLocked { actions.setQuality(quality) }
    }

    /// Why the print quality chosen cannot be had, such as after the design was given another printer.
    var qualityProblem: String? {
        guard !state.supportsAreTheDesigners, let quality = state.printer?.quality, let problem = state.offer(of: quality)?.problem, !problem.isEmpty else { return nil }
        return problem
    }

    /// How many are printed at once. What is typed past the most that can be asked for is that many.
    func setCopies(_ count: Int) {
        let count = min(max(count, 1), CopyPlacement.most)
        if count != state.copies, !state.parametersLocked { actions.setCopies(count) }
    }

    /// How many of an added design are printed. As `setCopies` otherwise.
    func setCount(_ count: Int, of added: AddedDesign) {
        let count = min(max(count, 1), CopyPlacement.most)
        if count != added.count, !state.parametersLocked { actions.setCount(count, ofAdded: added.id) }
    }

    /// Adds the saved designs among `files` to this one's print. Says whether there were any.
    @discardableResult
    func printWith(among files: [URL]) -> Bool {
        let designs = files.filter { $0.pathExtension.lowercased() == DocumentType.fileExtension }
        guard state.canPrintWith, !designs.isEmpty else { return false }
        for design in designs { actions.printWith(design) }
        show(.design)
        return true
    }

    /// Where Copy puts the design. A test has one of its own.
    @ObservationIgnored var pasteboard = NSPasteboard.general
    /// Says on the pasteboard which window's design was copied. Only that window can paste it, as
    /// another copy of the same design: in any other it would be a second design on the bed.
    private static let copied = NSPasteboard.PasteboardType("io.github.dhaulagiri.3dpo.copied-design")
    @ObservationIgnored private let copyName = UUID().uuidString

    var clipboard: ViewportClipboard {
        var clipboard = ViewportClipboard()
        clipboard.canCopy = { [state] in state.hasPart && state.previewing == nil }
        clipboard.onCopy = { [pasteboard, copyName] in
            pasteboard.clearContents()
            pasteboard.setString(copyName, forType: Self.copied)
        }
        clipboard.canPaste = { [state, pasteboard, copyName] in state.canAddCopy && pasteboard.string(forType: Self.copied) == copyName }
        clipboard.onPaste = { [actions] in actions.pasteCopy() }
        return clipboard
    }

    /// There is another number of copies on the bed: all of them are shown.
    func copiesChanged() {
        guard state.previewing == nil else { return }
        Task { viewport.fit() }
    }

    static let modelTypes = ["stl", "3mf"].compactMap { UTType(filenameExtension: $0) }

    /// Imports the first model file among `files`, dropped on the part.
    @discardableResult
    func importModel(among files: [URL]) -> Bool {
        guard !state.isTurnRunning,
              let file = files.first(where: Self.isModel) else { return false }
        changePart { [self] in
            actions.importModel(from: file)
        }
        return true
    }

    static func isModel(_ file: URL) -> Bool { ["stl", "3mf"].contains(file.pathExtension.lowercased()) }

    /// Whether the system counts the file as a picture: a PNG, JPEG, HEIC, SVG and so on.
    static func isPicture(_ file: URL) -> Bool {
        file.isFileURL && UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true
    }

    /// Files dropped on the part. The first model is imported; the pictures are attached to the
    /// message, as if they had been dropped on it, and the cursor goes there so the user can say
    /// what they are for. Anything else is left alone. Says whether anything was taken.
    @discardableResult
    func drop(_ files: [URL]) -> Bool {
        // A saved design dropped on the bed is printed with this one.
        let imported = importModel(among: files) || printWith(among: files)
        let pictures = files.filter(Self.isPicture)
        guard !pictures.isEmpty else { return imported }
        attach(pictures)
        showConversation(focusingPrompt: true)
        return true
    }

    // MARK: history

    /// The iteration on screen: the one being looked at, or the current one.
    var shownIteration: Iteration? {
        let id = state.previewing ?? state.head
        return state.iterations.first { $0.id == id }
    }

    /// Shows an iteration. Showing the current one ends the preview.
    func show(_ iteration: Iteration.ID) {
        let target = iteration == state.head ? nil : iteration
        closeEarlierRequest()
        guard target != state.previewing else { return }
        actions.preview(target)
    }

    func restore(_ iteration: Iteration.ID) {
        changePart { [actions] in actions.restore(iteration) }
    }

    /// The iteration the design came from: where Go Back leads. One that was itself brought back
    /// stands for the one whose code it has.
    var hasEarlierIteration: Bool {
        var next = state.head
        var seen: Set<Iteration.ID> = []
        while let id = next, seen.insert(id).inserted, let iteration = state.iterations.first(where: { $0.id == id }) {
            guard let restored = iteration.restoredFrom else { return iteration.parent != nil }
            next = restored
        }
        return false
    }

    func canRestore(_ iteration: Iteration.ID) -> Bool { !state.isTurnRunning && iteration != state.head }

    // MARK: file panels

    func chooseAttachments() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        panel.message = "Choose pictures or files for the agent to read."
        run(panel) { [weak self] in self?.attach($0) }
    }

    func chooseModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.modelTypes
        panel.prompt = "Import"
        panel.message = "Choose an STL or 3MF file."
        run(panel) { [weak self] in self?.importModel(among: $0) }
    }

    func chooseDesignToPrintWith() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(DocumentType.typeIdentifier), UTType(filenameExtension: DocumentType.fileExtension)].compactMap(\.self)
        panel.allowsMultipleSelection = true
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "Add to Print"
        panel.message = "Choose a saved 3-DPO design to print on the same bed as this one."
        run(panel) { [weak self] in self?.printWith(among: $0) }
    }

    private func run(_ panel: NSOpenPanel, then use: @escaping @MainActor ([URL]) -> Void) {
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { use(panel.urls) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}
