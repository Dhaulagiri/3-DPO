import AppKit
import Core
import Viewport

/// The pins of the request being written, and which earlier request's pins are on the part.
struct WindowPins {
    /// Those not sent yet. `PinList` keeps to the limits.
    var list = PinList()
    /// The one whose note is open in the prompt field, by its number.
    var selected: Int?
    /// The next click on the part says where a pin goes.
    var placing: ViewportPins.Placing?
    /// Raised to ask for the keyboard to move to the open note; lowered when it has.
    var noteWantsFocus = false
    /// Said in the prompt field after the part changed under the pins.
    var notice: String?

    /// The part they were put on, and its faces in words. They stay only on that one.
    var mesh: ViewportMesh?
    var faces: [NamedFace] = []

    /// The earlier request the user asked to see the pins of, and which of them is selected.
    var request: TranscriptItem.ID?
    var selectedSent: Int?

    /// The pins the user has let go of for a change to the part that may still be on its way.
    var letGo: PinList?
    /// The last prompt that was put back in the field.
    var takenBack: ReturnedPrompt.ID?
}

extension ViewportMesh {
    /// The same shape, whatever its bodies are printed in.
    func hasSameShape(as other: ViewportMesh) -> Bool {
        guard triangleCount == other.triangleCount, faces.count == other.faces.count, isCAD == other.isCAD else { return false }
        return withBytes(of: .positions) { mine in
            other.withBytes(of: .positions) { theirs in
                mine.count == theirs.count && (mine.isEmpty || memcmp(mine.baseAddress!, theirs.baseAddress!, mine.count) == 0)
            }
        }
    }
}

extension WindowModel {
    // MARK: placing

    /// Pins go on the current part once it is still. While the agent works or a control is being
    /// moved, the part may change under them at any moment.
    var canPlacePins: Bool {
        guard state.hasPart, canPick, !state.isTurnRunning, state.pendingValues.isEmpty || state.failedValue != nil else { return false }
        return ![.rebuilding, .building].contains(state.activity.phase)
    }

    var canAddPin: Bool { canPlacePins && !pins.list.isFull }

    /// Begins or ends placing pins. The 3D view takes the keyboard, so that the arrow keys and Return
    /// can do it too.
    func togglePlacing() {
        guard pins.placing == nil else { return stopPlacing() }
        guard canAddPin else { return }
        startPlacing(.new)
        say("Placing pin \(pins.list.nextNumber).")
    }

    func stopPlacing() { pins.placing = nil }

    func movePin(_ number: Int) {
        guard canPlacePins, let pin = pins.list.pin(number) else { return }
        select(pin: number)
        startPlacing(.moving(number))
        say("Moving pin \(number) from the \(place(of: pin, aloud: true)).")
    }

    private func startPlacing(_ placing: ViewportPins.Placing) {
        (pins.request, pins.notice) = (nil, nil)
        pins.placing = placing
        // The list and the notes are in the conversation, beside the part.
        show(.conversation)
        viewport.focus()
    }

    /// A spot for the pin that is being placed or moved, or for a new one from the context menu.
    func placePin(at pick: FacePick) {
        guard canPlacePins, pick.point?.count == 3 else { return }
        if case .moving(let number) = pins.placing {
            pins.placing = nil
            movePin(number, to: pick)
            select(pin: number, focusingNote: true)
            if let pin = pins.list.pin(number) { say("Pin \(number) moved to the \(place(of: pin, aloud: true)).") }
            return
        }
        if pins.list.isEmpty { (pins.mesh, pins.faces) = (state.mesh, state.shownFaces) }
        guard let number = pins.list.add(pick), let pin = pins.list.pin(number) else { return }
        if pins.list.isFull { pins.placing = nil }
        pins.notice = nil
        show(.conversation)
        select(pin: number, focusingNote: true)
        say("Pin \(number) placed on the \(place(of: pin, aloud: true)).")
    }

    /// Where the pin is dragged to.
    func movePin(_ number: Int, to pick: FacePick) {
        guard canPlacePins else { return }
        if pins.selected != number { select(pin: number) }
        pins.list.move(number, to: pick)
    }

    /// Where a pin goes that is put on the selected face without a click: its middle, or the point
    /// that was clicked on an imported model.
    private var selectedSpot: FacePick? {
        guard let selection = state.selection else { return nil }
        let signature = selection.reference.signature
        if signature.isPoint { return signature.vector.count == 3 ? FacePick(face: 0, point: signature.vector) : nil }
        return selection.face.flatMap(viewport.middle(ofFace:))
    }

    var canPinSelection: Bool { canAddPin && state.selection.map { $0.face != nil || $0.reference.signature.isPoint } ?? false }

    func pinSelection() {
        guard canPinSelection, let spot = selectedSpot else { return }
        pins.placing = nil
        placePin(at: spot)
    }

    /// What the keyboard's crosshair is over now.
    func aimed(at pick: FacePick?) {
        guard let pick, let point = pick.point else { return say("Beside the part") }
        say("\(faceName(pick.face, in: state.shownFaces, of: state.mesh)), \(spoken(Self.written(point)))")
    }

    // MARK: the list

    func setNote(_ note: String, of number: Int) { pins.list.setNote(note, of: number) }

    func removePin(_ number: Int) {
        guard pins.list.pin(number) != nil else { return }
        pins.list.remove(number)
        if pins.selected == number { pins.selected = nil }
        if pins.placing == .moving(number) { pins.placing = nil }
        say("Pin \(number) removed." + (pins.list.isEmpty ? "" : " The others keep their numbers."))
    }

    func select(pin number: Int, focusingNote: Bool = false) {
        guard let pin = pins.list.pin(number) else { return }
        (pins.request, pins.selected) = (nil, number)
        if canPick, let shown = viewportPin(pin) { viewport.turnToSee(shown) }
        if focusingNote { showConversation(); pins.noteWantsFocus = true }
    }

    /// Goes from pin to pin: those being written, or an earlier request's while they are shown.
    func stepPin(by step: Int) {
        func next(_ numbers: [Int], after current: Int?) -> Int? {
            guard !numbers.isEmpty else { return nil }
            guard let at = numbers.firstIndex(where: { $0 == current }) else { return step > 0 ? numbers.first : numbers.last }
            return numbers[(at + step + numbers.count) % numbers.count]
        }
        if let earlier = earlierRequest?.pinned {
            guard let number = next(earlier.pins.map(\.number), after: pins.selectedSent) else { return }
            select(sentPin: number)
            if let pin = earlier.pins.first(where: { $0.number == number }) { say(spokenName(of: pin)) }
        } else if let number = next(pins.list.map(\.number), after: pins.selected) {
            select(pin: number, focusingNote: true)
        }
    }

    /// Return in a note: on to the next pin while they are being placed, or else to the message.
    func finishNote() {
        pins.selected = nil
        if pins.placing == .new { viewport.focus() } else { promptWantsFocus = true }
    }

    /// The numbers of removed pins that the message or a note still names.
    var removedPinsNamed: [Int] {
        guard !pins.list.isEmpty else { return [] }
        return pins.list.removed(namedIn: ([draft] + pins.list.map(\.note)).joined(separator: "\n"))
    }

    // MARK: in words

    private static func written(_ point: [Double]) -> String {
        "at (\(point.map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined(separator: ", "))) mm"
    }

    private func faceName(_ face: Int, in faces: [NamedFace], of mesh: ViewportMesh?) -> String {
        if mesh?.isCAD == false { return "Imported model" }
        if faces.indices.contains(face) { return shown(faces[face].label) }
        return "Face \(face + 1)"
    }

    /// "Flat face facing up"
    func faceName(of pin: Pin) -> String { faceName(pin.face, in: pins.faces, of: pins.mesh) }

    /// "at (−0.315, −0.059, 0.394) in"
    func spot(of point: [Double]) -> String { shown(Self.written(point)) }

    private func place(of pin: Pin, aloud: Bool) -> String {
        let face = pins.mesh?.isCAD != false && pins.faces.indices.contains(pin.face) && aloud ? spoken(pins.faces[pin.face].label) : faceName(of: pin)
        return face.prefix(1).lowercased() + face.dropFirst()
    }

    func spokenName(of pin: Pin) -> String { "Pin \(pin.number), on the \(place(of: pin, aloud: true)): \(pin.line.isEmpty ? "no note yet" : pin.line)" }

    func spokenName(of pin: SentPin) -> String {
        "Pin \(pin.number)" + (pin.label.map { ", \(spoken($0))" } ?? "") + ": \(pin.note.isEmpty ? "no note" : pin.note)"
    }

    // MARK: when the part changes

    /// Does something that may change the part. With pins that have not been sent, it asks first.
    func changePart(_ change: @escaping @MainActor () -> Void) {
        let count = pins.list.count
        guard count > 0, pins.letGo != pins.list else { return change() }
        // A control that is being dragged asks many times over, and the last value is the one meant.
        let isAsking = pendingChange != nil
        pendingChange = change
        guard !isAsking else { return }
        let alert = NSAlert()
        alert.messageText = count == 1 ? "Take your pin off the part?" : "Take your \(count) pins off the part?"
        alert.informativeText = """
            You have not sent \(count == 1 ? "it" : "them") yet. Pins stay only on the part they were put on, so if this changes the part \
            \(count == 1 ? "the pin comes" : "they come") off. \(count == 1 ? "Its note is" : "Their notes are") then added to your message as text.
            """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Change the Part")
        askAboutPins(alert) { [weak self] response in
            guard let self, let change = pendingChange else { return }
            pendingChange = nil
            guard response == .alertSecondButtonReturn else { return }
            pins.letGo = pins.list
            change()
        }
    }

    /// Keeps the pins in step with the design. Called whenever it has changed.
    func followPins() {
        if let returned = state.returnedPrompt, returned.id != pins.takenBack { takeBack(returned) }
        if pins.placing != nil, !canPlacePins { pins.placing = nil }
        if state.previewing == nil, !pins.list.isEmpty, let mesh = state.mesh, pins.mesh.map(mesh.hasSameShape(as:)) != true { takePinsOff() }
    }

    /// The part is another one now. The notes go on in the message.
    private func takePinsOff() {
        let notes = pins.list.filter { !$0.line.isEmpty }.map { "On the \(place(of: $0, aloud: false)): \($0.line)" }
        let count = pins.list.count
        clearPins()
        draft = ([draft.trimmingCharacters(in: .whitespacesAndNewlines)] + notes).filter { !$0.isEmpty }.joined(separator: "\n")
        let what = count == 1 ? "The part changed, so your pin came off it." : "The part changed, so your \(count) pins came off it."
        let notice = what + (notes.isEmpty ? "" : notes.count == 1 ? " Its note is in your message." : " Their notes are in your message.")
        pins.notice = notice
        say(notice)
    }

    private func clearPins() {
        (pins.list, pins.selected, pins.placing, pins.notice, pins.letGo) = (PinList(), nil, nil, nil, nil)
    }

    /// Puts a request that was not sent back in the field, unless something has been written there since.
    private func takeBack(_ returned: ReturnedPrompt) {
        pins.takenBack = returned.id
        guard draft.isEmpty, pins.list.isEmpty, attachments.isEmpty else { return }
        let prompt = returned.prompt
        (draft, attachments, pins.list) = (prompt.text, prompt.attachments, prompt.pins)
        // They are on it as it is now, for the user to move.
        if state.previewing == nil { (pins.mesh, pins.faces) = (state.mesh, state.shownFaces) }
    }

    // MARK: sending

    /// The pins with a picture of them, for the request that is about to go. The field is left empty.
    func takePins(into prompt: inout Prompt) {
        guard !pins.list.isEmpty else { return pins.notice = nil }
        // They are on the current part, and so is the request.
        if state.previewing != nil { actions.preview(nil) }
        prompt.pins = pins.list
        if let mesh = pins.mesh {
            let shown = pins.list.compactMap { ViewportPin(number: $0.number, point: $0.point, normal: $0.normal) }
            prompt.pinPicture = viewport.pinPicture(of: mesh, pins: shown, highlight: state.selection?.face, bodyColours: bodyColours)
        }
        clearPins()
    }

    // MARK: an earlier request's pins

    /// The requests whose pins are on an iteration, leaving out those that were never sent.
    private func requests(on iteration: Iteration.ID) -> [TranscriptItem] {
        state.requestsPinned(to: iteration).filter { $0.pinned?.pins.contains { $0.label != nil } ?? false }
    }

    /// The request whose pins are on the part: the last one made of the iteration being looked at, or
    /// the one the user asked for.
    var earlierRequest: TranscriptItem? {
        if let iteration = state.previewing {
            let all = requests(on: iteration)
            return all.first { $0.id == pins.request } ?? all.last
        }
        guard let asked = pins.request, let head = state.head, !state.isTurnRunning, state.pendingValues.isEmpty else { return nil }
        return requests(on: head).first { $0.id == asked }
    }

    /// Where the request on the part is among those of the same iteration, "2 of 3". `nil` for the only one.
    var earlierRequestPlace: (number: Int, count: Int)? {
        guard let shown = earlierRequest, let iteration = shown.pinned?.iteration else { return nil }
        let all = requests(on: iteration)
        return all.count > 1 ? all.firstIndex { $0.id == shown.id }.map { ($0 + 1, all.count) } : nil
    }

    func stepEarlierRequest(by step: Int) {
        guard let shown = earlierRequest, let iteration = shown.pinned?.iteration else { return }
        let all = requests(on: iteration)
        guard let at = all.firstIndex(where: { $0.id == shown.id }), all.indices.contains(at + step) else { return }
        (pins.request, pins.selectedSent) = (all[at + step].id, nil)
    }

    /// Whether the pins of a request can be shown on the part again.
    func canShowPins(of item: TranscriptItem) -> Bool {
        guard let pinned = item.pinned, let iteration = pinned.iteration, state.number(of: iteration) != nil else { return false }
        return pinned.pins.contains { $0.label != nil } && (iteration != state.head || !state.isTurnRunning)
    }

    /// Goes to the iteration a request's pins are on, and shows them there.
    func showPins(of item: TranscriptItem, selecting number: Int? = nil) {
        guard canShowPins(of: item), let iteration = item.pinned?.iteration else { return }
        show(iteration)
        (pins.placing, pins.request) = (nil, item.id)
        if let number { select(sentPin: number) }
    }

    func select(sentPin number: Int) {
        pins.selectedSent = number
        if let pin = earlierRequest?.pinned?.pins.first(where: { $0.number == number }), let shown = viewportPin(pin) { viewport.turnToSee(shown) }
    }

    func closeEarlierRequest() { (pins.request, pins.selectedSent) = (nil, nil) }

    // MARK: the 3D view

    private func viewportPin(_ pin: Pin) -> ViewportPin? {
        ViewportPin(number: pin.number, point: pin.point, normal: pin.normal, isSelected: pin.number == pins.selected)
    }

    private func viewportPin(_ pin: SentPin) -> ViewportPin? {
        ViewportPin(number: pin.number, point: pin.point, normal: pin.normal, isSelected: pin.number == pins.selectedSent, isSent: true)
    }

    var viewportPins: ViewportPins {
        var shown = ViewportPins()
        if let earlier = earlierRequest?.pinned {
            // The iteration may still be being built, with another part on screen until it is.
            shown.pins = state.previewing != nil && state.activity.phase == .building ? [] : earlier.pins.compactMap(viewportPin)
            shown.name = { [weak self] number in
                self?.earlierRequest?.pinned?.pins.first { $0.number == number }.flatMap { self?.spokenName(of: $0) } ?? "Pin \(number)"
            }
            shown.onSelect = { [weak self] in self?.select(sentPin: $0) }
            return shown
        }
        guard state.previewing == nil, shownBed == nil else { return shown }
        shown.pins = pins.list.compactMap(viewportPin)
        shown.placing = pins.placing
        shown.name = { [weak self] number in self?.pins.list.pin(number).flatMap { self?.spokenName(of: $0) } ?? "Pin \(number)" }
        shown.onPlace = { [weak self] in self?.placePin(at: $0) }
        shown.onMove = { [weak self] in self?.movePin($0, to: $1) }
        shown.onSelect = { [weak self] in self?.select(pin: $0, focusingNote: true) }
        shown.onAim = { [weak self] in self?.aimed(at: $0) }
        shown.onCancel = { [weak self] in self?.stopPlacing() }
        return shown
    }
}
