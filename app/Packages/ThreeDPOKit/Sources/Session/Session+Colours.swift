import Core
import DesignDocument
import Foundation

/// A choice for one body, or for one filament slot of an imported project, that is not yet saved,
/// and what was chosen before it.
struct ColourChange {
    /// The body's label, or "filament 2" for a slot.
    var label: String
    var isColour: Bool
    var before: [String: BodyChoice]
    /// Set for a slot of a project, with the choices of every slot before.
    var slot: Int?
    var slotsBefore: [Int: BodyChoice] = [:]
}

// The colours and filaments of a design in several colours. A choice is kept in the design's own
// printer.toml, as the supports are, and unlike them it can be undone: it shows in the part.
extension Session {
    // MARK: DesignActions

    /// The window shows the choice at once. A colour panel sends a colour for every point the
    /// pointer passes, so the design is saved, built and sliced once it has been still for a moment.
    public func setBody(_ label: String, to choice: BodyChoice) {
        guard !state.parametersLocked, !isClosed, var settings = printer else { return }
        let now = settings.bodies[label] ?? BodyChoice()
        guard choice != now else { return }
        let isColour = choice.colour != now.colour
        // Each control that is used is a step of its own.
        if colourChange.map({ $0.label != label || $0.isColour != isColour }) ?? true { commitTweakNow() }
        if colourChange == nil { colourChange = ColourChange(label: label, isColour: isColour, before: settings.bodies) }
        settings.bodies[label] = choice == BodyChoice() ? nil : choice
        state.printer = settings
        outdateSlice()
        waitForColours()
    }

    /// A colour panel sends a colour for every point the pointer passes, so the choice is saved once
    /// it has been still for a moment.
    private func waitForColours() {
        colourTimer?.cancel()
        colourTimer = Task { [weak self, pause = environment.tweakPause] in
            try? await Task.sleep(for: pause)
            if !Task.isCancelled { self?.commitColoursNow() }
        }
    }

    /// The window shows the choice at once, and the project is sliced again once it has been still
    /// for a moment. Only the slot's colour and filament change; what is painted in it, the
    /// supports and every other setting stay the designer's.
    public func setProjectSlot(_ slot: Int, to choice: BodyChoice) {
        guard !state.parametersLocked, !isClosed, state.supportsAreTheDesigners, state.projectSlots.contains(where: { $0.slot == slot }) else { return }
        let now = record.projectSlots[slot] ?? BodyChoice()
        guard choice != now else { return }
        let isColour = choice.colour != now.colour
        if colourChange.map({ $0.slot != slot || $0.isColour != isColour }) ?? true { commitTweakNow() }
        if colourChange == nil {
            colourChange = ColourChange(label: "filament \(slot)", isColour: isColour, before: [:], slot: slot, slotsBefore: record.projectSlots)
        }
        record.projectSlots[slot] = choice == BodyChoice() ? nil : choice
        showProjectPrint()
        outdateSlice()
        waitForColours()
    }

    // MARK: saving it

    /// Saves a choice that is waiting, as one undo step.
    func commitColoursNow() {
        guard let change = colourChange else { return }
        colourTimer?.cancel()
        (colourTimer, colourChange) = (nil, nil)
        if change.slot != nil { return commitSlots(change) }
        guard let settings = state.printer else { return }
        guard settings.bodies != change.before else {
            // Back at what it was. A slice it stopped is made again.
            showFigures()
            return startSlice()
        }
        adopt(settings)
        tellAgentColours()
        recordChoice(Words.colourAction(change), from: change.before, to: settings.bodies) { [weak self] in self?.putBack($0) }
    }

    /// The colours before or after an undone choice. Other settings stay as they are now.
    private func putBack(_ bodies: [String: BodyChoice]) {
        guard var settings = printer, settings.bodies != bodies else { return }
        settings.bodies = bodies
        endPreview()
        adopt(settings)
        tellAgentColours()
    }

    private func commitSlots(_ change: ColourChange) {
        let slots = record.projectSlots
        guard slots != change.slotsBefore else {
            showFigures()
            return startSlice()
        }
        sliceAgain()
        recordChoice(Words.colourAction(change), from: change.slotsBefore, to: slots) { [weak self] in self?.putBack(slots: $0) }
    }

    /// The slots before or after an undone choice.
    private func putBack(slots: [Int: BodyChoice]) {
        guard record.projectSlots != slots else { return }
        record.projectSlots = slots
        endPreview()
        showProjectPrint()
        outdateSlice()
        sliceAgain()
    }

    /// The project is sliced again as it is. Its checks do not ask about colours, so it is not built.
    private func sliceAgain() {
        work.add { [self] _ in
            await prepare()
            await stopSlicing()
            sliced = nil
            startSlice()
        }
    }

    private func tellAgentColours() {
        record.notesForAgent.removeAll { $0.hasPrefix(AgentText.coloursPrefix) }
        tellAgent(AgentText.colours(state.printer?.bodies ?? [:], part: state.printer?.colour))
    }

    /// A swatch is pressed once, so the colour of a part in one piece is saved at once, as its own
    /// undo step.
    public func setPartColour(_ colour: String?) {
        guard !state.parametersLocked, !isClosed, let settings = printer, settings.colour != colour else { return }
        commitTweakNow()
        commitColoursNow()
        let before = settings.colour
        putBack(partColour: colour)
        recordChoice("Change Color of Part", from: before, to: colour) { [weak self] in self?.putBack(partColour: $0) }
    }

    private func putBack(partColour colour: String?) {
        guard var settings = printer, settings.colour != colour else { return }
        settings.colour = colour
        endPreview()
        adopt(settings)
        tellAgentColours()
    }

    // MARK: the picture

    /// The current iteration's picture and 3D data are brought up to date once it has been built in
    /// other colours than it was recorded in. Its code is the same. Runs inside a job, after a build.
    func refreshColours() async {
        guard let built, let report = built.report, let head = state.headIteration, head.codeHash == built.hash, !report.mesh.bodies.isEmpty else { return }
        let kept = package.cachedFile(PackageLayout.Cached.mesh, of: head.id).flatMap { try? ViewportMesh(data: $0) }
        guard kept?.bodies != report.mesh.bodies else { return }
        package.attach(preview: await environment.picture?(report.mesh), cachedFiles: cachedFiles(report), to: head.id)
    }
}
