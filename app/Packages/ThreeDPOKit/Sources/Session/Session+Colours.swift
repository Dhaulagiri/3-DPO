import Core
import DesignDocument
import Foundation

/// A choice for one body that is not yet saved, and what was chosen before it.
struct ColourChange {
    var label: String
    var isColour: Bool
    var before: [String: BodyChoice]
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
        state.sliceIsCurrent = false
        withdrawPrintFile()
        colourTimer?.cancel()
        colourTimer = Task { [weak self, pause = environment.tweakPause] in
            try? await Task.sleep(for: pause)
            if !Task.isCancelled { self?.commitColoursNow() }
        }
    }

    // MARK: saving it

    /// Saves a choice that is waiting, as one undo step.
    func commitColoursNow() {
        guard let change = colourChange, let settings = state.printer else { return }
        colourTimer?.cancel()
        (colourTimer, colourChange) = (nil, nil)
        guard settings.bodies != change.before else {
            // Back at what it was.
            showFigures()
            return rest()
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
