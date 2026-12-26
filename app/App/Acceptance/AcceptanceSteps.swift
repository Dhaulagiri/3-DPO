import AppKit
import AppUI
import Core

/// The steps, in the order of docs/architecture.md.
extension AcceptanceRun {
    static let firstPrompt = "A small-parts tray, 100 x 60 x 25 mm, with three compartments."

    // MARK: 1

    func newDesign() async throws -> [String] {
        try await newDocument()
        let turn = try await turn(Self.firstPrompt)
        evidence["turn"] = turn.evidence
        return turn.problems + part(try design().session.state)
    }

    // MARK: 2

    func stepper() async throws -> [String] {
        let document = try designWithPart(), state = document.session.state, driver = try driver
        guard let parameter = Self.parameterToRaise(state.parameters) else { throw CannotRun(reason: "The design has no size that a stepper changes.") }
        driver.choose("Design")
        let name = "stepper-\(parameter.name)"
        await WindowDriver.wait(.seconds(5)) { driver.control(identifier: name, .increment) != nil }
        guard let arrow = driver.control(identifier: name, .increment) else { throw CannotRun(reason: "The stepper for \(parameter.name) was not found in the window.") }

        let before = state.iterations.count
        let began = ContinuousClock.now
        WindowDriver.perform(.increment, on: arrow)
        let finished = await WindowDriver.wait(.seconds(60), every: .milliseconds(5)) {
            state.iterations.count == before + 1 && state.pendingValues.isEmpty && state.sliceIsCurrent
        }
        let seconds = Self.seconds(since: began)
        await settle()
        evidence["parameter"] = parameter.name
        evidence["from"] = parameter.value.number ?? 0
        evidence["to"] = state.parameters.first { $0.name == parameter.name }?.value.number ?? 0
        evidence["seconds"] = seconds
        var problems = part(state)
        if state.iterations.count != before + 1 || state.iterations.last?.kind != .tweak { problems.append("One press did not make exactly one new iteration.") }
        if !finished { problems.append("The print figures were not up to date after 60 seconds.") } else if seconds > 3 {
            problems.append(String(format: "The print figures took %.1f seconds to be up to date. The aim is 3.", seconds))
        }
        return problems
    }

    /// The height if there is one, since raising it suits any tray, and otherwise another size.
    private static func parameterToRaise(_ parameters: [Parameter]) -> Parameter? {
        let sizes = parameters.filter { $0.kind == .length && $0.value.number != nil }
        let details = ["WALL", "FLOOR", "DIVIDER", "LIP", "RIM", "BASE", "RADIUS", "CHAMFER", "FILLET", "CORNER"]
        let plain = sizes.filter { size in !details.contains { size.name.contains($0) } }
        for wanted in ["HEIGHT", "WIDTH", "DEPTH", "LENGTH"] {
            if let found = plain.first(where: { $0.name.contains(wanted) }) { return found }
        }
        return plain.first ?? sizes.first
    }

    // MARK: 3

    func askAboutFace() async throws -> [String] {
        let document = try designWithPart(), state = document.session.state, driver = try driver
        guard let mesh = state.mesh, let feature = TrayFeature.best(in: mesh) else {
            throw CannotRun(reason: "No divider or compartment floor could be told for sure on this part.")
        }
        // The 3D view offers each face as a button, in the part's own order.
        let shown = mesh.faces.filter { $0.triCount > 0 }, faces = driver.faces
        if faces.count == shown.count, let place = shown.firstIndex(where: { $0.index == feature.face }) {
            WindowDriver.perform(.press, on: faces[place])
            evidence["route"] = "the face was clicked in the 3D view"
        }
        if await !WindowDriver.wait(.seconds(10), for: { state.selection?.face == feature.face }) {
            document.session.selectFace(FacePick(face: feature.face, point: [feature.point.x, feature.point.y, feature.point.z].map(Double.init)))
            evidence["route"] = "the face was chosen as a click does, because the view could not be clicked"
            await WindowDriver.wait(.seconds(10)) { state.selection?.face == feature.face }
        }
        guard let selection = state.selection, selection.face == feature.face else { return ["The face could not be selected."] }
        evidence["face"] = ["label": selection.reference.label, "description": selection.reference.description]
        await settle()
        keepPart(document, as: "3-before")
        await picture("3-face-selected")

        guard driver.choose("Ask About This") else { return ["Ask About This could not be chosen."] }
        // For the scorer. The outer size is to stay as it is.
        let middle = [feature.point.x, feature.point.y].map(Double.init)
        write([
            "request": feature.request, "target": ["kind": "face", "near": middle], "expect": [String: Any](),
            "bbox": ["xmin": 0, "xmax": 0, "ymin": 0, "ymax": 0, "zmin": 0, "zmax": 0],
            "thickness": [
                "kind": feature.kind.rawValue, "axis": feature.axis, "change": 1.0, "was": Double(feature.thickness),
                "point": [feature.point.x, feature.point.y, feature.point.z].map(Double.init),
            ],
        ], to: "3-case.json")
        let before = state.iterations.count
        let turn = try await turn(feature.request)
        evidence["turn"] = turn.evidence
        evidence["feature"] = feature.kind.rawValue
        keepPart(document, as: "3-after")
        var problems = turn.problems + part(state)
        if state.iterations.count != before + 1 { problems.append("The request did not make exactly one new iteration.") }
        return problems
    }

    // MARK: 4

    func goBack() async throws -> [String] {
        let document = try designWithPart(), state = document.session.state, driver = try driver
        await settle()
        let before = state.iterations
        guard let head = state.head, let at = before.firstIndex(where: { $0.id == head }), at > 0 else {
            throw CannotRun(reason: "There was only one iteration, so there was nothing to go back to.")
        }
        // Two back, or as far as there is.
        let target = max(at - 2, 0), wanted = before[target]
        evidence["from"] = at + 1
        evidence["to"] = target + 1
        // What choosing a row of the list of iterations sends.
        document.session.preview(wanted.id)
        evidence["route"] = "the iteration was shown as clicking its row does, and restored with the menu"
        guard await WindowDriver.wait(.seconds(60), for: { state.previewing == wanted.id && !document.session.isBusy }) else {
            return ["Iteration \(target + 1) could not be shown."]
        }
        guard driver.choose("Restore Shown Iteration") else { return ["Restore Shown Iteration could not be chosen."] }
        await WindowDriver.wait(.seconds(60)) { state.iterations.count > before.count }
        await settle()

        var problems = part(state)
        if state.iterations.count != before.count + 1 { problems.append("Going back did not make exactly one new iteration.") }
        if !zip(before, state.iterations).allSatisfy({ $0.id == $1.id }) { problems.append("An earlier iteration was removed or moved.") }
        if state.head != state.iterations.last?.id || state.iterations.last?.kind != .restore { problems.append("The new iteration is not the one on top.") }
        if state.iterations.last?.codeHash != wanted.codeHash { problems.append("The part is not the one of iteration \(target + 1).") }
        if at < 2 { problems.append("There was only one iteration to go back, not two, because an earlier step did not add its own.") }
        return problems
    }

    // MARK: 5

    func undoAndRedo() async throws -> [String] {
        let document = try designWithPart(), state = document.session.state, driver = try driver
        await settle()
        guard let start = state.headIteration else { throw CannotRun(reason: "There was no iteration to undo.") }
        let count = state.iterations.count
        evidence["undoCalled"] = document.undoManager?.undoMenuItemTitle ?? ""
        evidence["before"] = Self.facts(state)
        guard driver.choose(action: NSSelectorFromString("undo:")) else { return ["Undo could not be chosen in the Edit menu."] }
        await WindowDriver.wait(.seconds(30)) { state.head != start.id }
        await settle()
        evidence["afterUndo"] = Self.facts(state)
        var problems: [String] = []
        if state.head != start.parent { problems.append("Undo did not go to the iteration before.") }
        if state.iterations.count != count { problems.append("Undo changed how many iterations there are.") }

        guard driver.choose(action: NSSelectorFromString("redo:")) else { return problems + ["Redo could not be chosen in the Edit menu."] }
        await WindowDriver.wait(.seconds(30)) { state.head == start.id }
        await settle()
        if state.head != start.id { problems.append("Redo did not come forward again.") }
        if state.iterations.count != count { problems.append("Redo changed how many iterations there are.") }
        return problems + part(state, as: "afterRedo")
    }

    // MARK: 6

    func reopen() async throws -> [String] {
        let file = request.folder.appending(component: "Tray.3dpo")
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: request.folder.appending(component: "before-quitting.json")),
              let before = try? JSONSerialization.jsonObject(with: data) as? NSDictionary else {
            throw CannotRun(reason: "The design was not saved before the app was quit.")
        }
        // What opening the file in the Finder does.
        let (opened, _) = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: true)
        guard let document = opened as? Document else { throw CannotRun(reason: "The saved design did not open.") }
        try await adopt(document)
        let after = Self.snapshot(of: document)
        write(after, to: "after-reopening.json")
        let words = ["iterations": "history", "current": "current iteration", "conversation": "conversation", "code": "design", "size": "size",
                     "triangles": "shape", "parameters": "parameters", "checks": "checks", "figures": "print figures", "title": "name",
                     "agentConversation": "link to the agent’s conversation"]
        var problems = words.keys.sorted().filter { !((before[$0] as? NSObject)?.isEqual(after[$0]) ?? false) }.map { "The \(words[$0]!) was not the same after reopening." }
        problems += part(document.session.state)

        // Whether the agent is still in the same conversation. It has not been seen to work with
        // Codex, and it costs a turn, so Claude is not asked.
        if request.agent == .codex, document.session.state.hasPart {
            let sessions = { document.session.record.agentSessions[self.request.agent] ?? "" }
            let session = sessions(), size = document.session.state.size ?? [], count = document.session.state.transcript.count
            let turn = try await turn("What is the tray's outer size?")
            var followUp = turn.evidence
            followUp["problems"] = turn.problems
            followUp["sameConversation"] = !session.isEmpty && sessions() == session
            followUp["size"] = size
            // Everything before the question is as it was, and only the question has been added.
            followUp["repeatedNothing"] = turn.evidence["promptsAdded"] as? Int == 1
                && document.session.state.transcript.prefix(count).map(\.id.uuidString) == (before["conversation"] as? [String] ?? []).map { String($0.prefix(36)) }
            evidence["followUp"] = followUp
        }
        return problems
    }

    // MARK: 7

    func printFile() async throws -> [String] {
        let document = try designWithPart(), state = document.session.state, driver = try driver
        let links = { (AppEnvironment.shared.recordedLinks ?? []).map(\.absoluteString) }
        let linksBefore = links().count
        // The part is sliced after every change, and the file is then offered without being asked for.
        await WindowDriver.wait(.seconds(180)) { state.printFile != nil || (state.activity.phase == .failed && !document.session.isBusy) }
        guard let print = state.printFile else { return ["No print file was made: \(state.activity.text)"] }
        var problems: [String] = []
        evidence["file"] = print.file.path(percentEncoded: false)
        evidence["name"] = print.name
        evidence["figures"] = print.summary.figures(in: state.units)
        if !FileManager.default.fileExists(atPath: print.file.path) { problems.append("The sliced file is not there.") }
        if links().count != linksBefore { problems.append("A link was asked for before the button was pressed.") }

        await WindowDriver.wait(.seconds(10)) { driver.control(named: "Send to Bambu Connect") != nil }
        guard driver.press("Send to Bambu Connect") else { return problems + ["The Send to Bambu Connect button was not found."] }
        await WindowDriver.wait(.seconds(10)) { links().count > linksBefore }
        let expected = BambuConnectLink.importing(print.file, named: print.name)?.absoluteString ?? ""
        let asked = Array(links().dropFirst(linksBefore))
        evidence["links"] = asked
        evidence["expectedLink"] = expected
        if asked != [expected] { problems.append("The link recorded is not the one for this file.") }
        await WindowDriver.wait(.seconds(5)) { driver.words.contains { $0.contains("was recorded, not sent") } }
        evidence["windowSaysRecorded"] = driver.words.contains { $0.contains("was recorded, not sent") }
        return problems
    }

    // MARK: 8

    func modelFile() async throws -> [String] {
        let model = request.folder.appending(component: "model.stl")
        guard FileManager.default.fileExists(atPath: model.path) else { throw CannotRun(reason: "The model file was not made.") }
        try await newDocument()
        let document = try design(), state = document.session.state
        // What Import Model… sends once a file has been chosen in its panel.
        document.session.importModel(from: model)
        evidence["route"] = "the file was handed over as the Import Model panel does"
        await settle()
        evidence["imported"] = Self.facts(state)
        guard state.hasPart, let before = state.size, before.count == 3 else { return ["The model did not open: \(state.activity.text)"] }
        await picture("8-model-opened")

        let turn = try await turn("Add a 2 mm thick base under this part.")
        evidence["turn"] = turn.evidence
        var problems = turn.problems + part(state)
        let after = state.size ?? before
        evidence["grewBy"] = after[2] - before[2]
        if abs(after[2] - before[2] - 2) > 0.06 { problems.append(String(format: "The part grew by %.2f mm in height, not 2.", after[2] - before[2])) }
        return problems
    }

    // MARK: 9

    /// Sends the agent nothing: the supports are the user's own choice.
    func supports() async throws -> [String] {
        let model = request.folder.appending(component: "overhang.stl"), button = "Turn On Tree Supports"
        guard FileManager.default.fileExists(atPath: model.path) else { throw CannotRun(reason: "The model file was not made.") }
        await putAway(as: "Model with Base.3dpo")
        try await newDocument()
        let document = try design(), state = document.session.state, driver = try driver
        document.session.importModel(from: model)
        await settle()
        driver.choose("Design")
        var problems = part(state, as: "before")
        guard state.hasPart, let before = state.sliceSummary else { return problems }
        func overhangs() -> Check? { state.checks.first { $0.name == "overhangs" } }
        if before.hasSupports { problems.append("The design had supports before they were turned on.") }
        if overhangs()?.status != .warn { problems.append("The overhang check did not warn: \(overhangs()?.detail ?? "there was none")") }

        await WindowDriver.wait(.seconds(5)) { driver.control(named: button) != nil }
        evidence["supportsBefore"] = driver.popUps
        await picture("9-overhang")
        guard driver.press(button) else {
            evidence["windowShowed"] = driver.words
            return problems + ["There was no \(button) button in the window."]
        }
        let finished = await WindowDriver.wait(.seconds(180)) {
            state.sliceIsCurrent && state.sliceSummary?.hasSupports == true && !document.session.isBusy
        }
        await WindowDriver.wait(.seconds(5)) { driver.popUps.contains("Tree") && driver.control(named: button) == nil }
        problems += part(state)
        evidence["supportsAfter"] = driver.popUps
        if !driver.popUps.contains("Tree") { problems.append("Supports did not read Tree in the window.") }
        if !driver.words.contains(where: { $0.contains("with supports") }) { problems.append("The window’s figures did not say “with supports”.") }
        if !finished { problems.append("The part was not sliced again with supports.") }
        if let after = state.sliceSummary, after.grams <= before.grams { problems.append("The filament did not go up.") }
        if overhangs()?.status != .ok { problems.append("The overhang check did not turn green: \(overhangs()?.detail ?? "there was none")") }
        if !(AppEnvironment.shared.recordedLinks ?? []).isEmpty || state.printFile != nil { problems.append("A print file was prepared without being asked for.") }
        return problems
    }

    // MARK: one starter example

    /// Presses one of the examples in an empty conversation and sends it.
    func example() async throws -> [String] {
        guard let example = request.example else { throw CannotRun(reason: "No example was named.") }
        try await newDocument()
        let document = try design(), state = document.session.state, driver = try driver, prompt = example.prompt(in: state.units)
        var problems: [String] = []
        evidence["example"] = example.name
        await WindowDriver.wait(.seconds(10)) { driver.control(named: prompt) != nil }
        if !driver.press(prompt) { problems.append("The example was not offered in the empty conversation.") }

        let turn = try await turn(prompt)
        evidence["turn"] = turn.evidence
        problems += turn.problems + part(state)
        // What the agent could know of colour, in the folder it worked in.
        let folder = AppEnvironment.workingFolders().appending(component: document.session.record.workingFolder.uuidString)
        let instructions = (try? String(contentsOf: folder.appending(component: "AGENTS.md"), encoding: .utf8)) ?? ""
        evidence["guide"] = [
            "wasThere": FileManager.default.fileExists(atPath: folder.appending(component: Self.guide).path),
            "wasNamed": instructions.contains(Self.guide),
        ]
        let colours = Set(state.bodies.compactMap(\.colour)).count
        if example.isColoured, state.hasPart, colours < 2 { problems.append("The example asks for more than one color, and the part has one.") }
        keepPart(document, as: "example")
        await picture("1-conversation")
        driver.choose("Design")
        for page in 0..<3 {
            driver.scrollInspector(toPage: page)
            try? await Task.sleep(for: .milliseconds(400))
            await picture("1-design-\(page + 1)")
        }
        evidence["windowShowed"] = driver.words.filter { $0.contains("olor") }
        driver.scrollInspector(toPage: 0)
        return problems
    }

    private static let guide = "COLOR-GUIDE.md"
}
