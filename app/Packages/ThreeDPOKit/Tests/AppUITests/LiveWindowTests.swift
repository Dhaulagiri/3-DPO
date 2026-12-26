import AppKit
@testable import AppUI
import Core
import DesignDocument
import Session
import Synchronization
import TestSupport
import Testing
@testable import Viewport

/// The window on a real document and session, with a scripted agent and the fake engine: what the
/// user sees while the state changes by itself. No agent and no Python is started.
@MainActor @Suite(.serialized) struct LiveWindowTests {
    static let firstPrompt = "Make a block 40 x 20 x 10 mm with a 6 mm hole straight down through the middle."

    @Test func aTurnIsFollowedFromTheFirstWordToTheIteration() async throws {
        let live = try await LiveWindow("block-claude", pace: .milliseconds(15), layout: WindowLayout(sidebarShown: true))
        let window = live.window
        #expect(window.window.title == "Untitled")
        window.model.draft = Self.firstPrompt
        window.model.send()
        // Everything that was on screen at some moment of the turn.
        var seen: Set<String> = []
        while live.document.session.isBusy {
            await window.settle()
            seen.formUnion(window.words())
            guard live.state.isTurnRunning else { continue }
            #expect(!window.model.isEnabled(.useCodex) && !window.model.isEnabled(.sendToBambuConnect) && !window.model.canSend)
        }
        for text in ["Stop", "Status: Claude is writing…"] { #expect(seen.contains(text), "\(text)") }

        await window.settle()
        let words = window.words()
        for text in ["Wrote part.py", "Built the part and ran the checks", "Send", "Status: Sliced · 58 min · 4.0 g · 4.4 ft", "Overall size: 1.57 by 0.79 by 0.39 inches"] {
            #expect(words.contains(text), "\(text)")
        }
        // The sidebar's heading and the one iteration.
        #expect(window.views(NSTableView.self).first?.numberOfRows == 2)
        #expect(!words.contains("Stop"))
        #expect(window.surface?.mesh == live.state.mesh && live.state.mesh != nil)
        #expect(window.window.title == "Block")
    }

    @Test func aPermissionCardIsAnsweredAndAnotherIsWithdrawn() async throws {
        let live = try await LiveWindow("block-claude-permissions")
        live.window.model.draft = "Run it"
        live.window.model.send()
        try await live.wait { live.window.model.pendingPermission != nil }
        #expect(live.window.words().isSuperset(of: ["Permission needed", "Allow", "Deny", "Running a command: python3 -c \"print(6 * 7)\"…"]))
        #expect(live.window.words().contains("Status: Claude is waiting for you"))
        live.window.model.perform(.allow)
        try await live.settle()
        #expect(live.window.words().contains("Allowed") && !live.window.words().contains("Allow"))
        // Stopping while a request waits withdraws it.
        live.window.model.draft = "Run another"
        live.window.model.send()
        try await live.wait { live.window.model.pendingPermission != nil }
        live.window.model.perform(.stop)
        try await live.settle()
        #expect(live.window.words().contains("No longer needed"))
        #expect(!live.window.model.isEnabled(.allow) && !live.window.model.isEnabled(.stop))
    }

    /// Chooses a command the way the Edit menu does: from the keyboard's focus outwards.
    private func choose(_ command: String, in live: LiveWindow) async throws -> String {
        let action = Selector(command)
        var target = live.window.window.firstResponder
        while let next = target, !next.responds(to: action) { target = next.nextResponder }
        let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
        #expect((target as? any NSMenuItemValidation)?.validateMenuItem(item) == true)
        #expect(live.window.window.firstResponder?.tryToPerform(action, with: nil) == true)
        try await live.settle()
        return item.title
    }

    @Test func undoActsOnTheDesignWhileThePromptHasTheKeyboard() async throws {
        let live = try await LiveWindow("block-claude")
        try await live.turn(Self.firstPrompt)
        let text = try #require(live.window.views(PromptNSTextView.self).first)
        live.window.window.makeFirstResponder(text)
        text.insertText("Make it taller", replacementRange: text.selectedRange())

        #expect(try await choose("undo:", in: live) == "Undo Agent Change")
        #expect(!live.state.hasPart && live.window.surface?.mesh == nil)
        #expect(text.string == "Make it taller" && live.window.model.draft == "Make it taller")
        #expect(live.window.window.firstResponder === text)

        #expect(try await choose("redo:", in: live) == "Redo Agent Change")
        #expect(live.state.hasPart && live.window.surface?.mesh == live.state.mesh)
        #expect(text.string == "Make it taller" && live.window.model.draft == "Make it taller")
    }

    @Test func copyAndPasteInThe3DViewPrintOneMoreAndUndoTakesItBack() async throws {
        let live = try await LiveWindow("block-claude")
        try await live.turn(Self.firstPrompt)
        let pasteboard = NSPasteboard.withUniqueName(), surface = try #require(live.window.surface)
        defer { pasteboard.releaseGlobally() }
        live.window.model.pasteboard = pasteboard
        surface.clipboard = live.window.model.clipboard
        live.window.window.makeFirstResponder(surface)
        _ = try await choose("copy:", in: live)
        _ = try await choose("paste:", in: live)
        #expect(live.state.copies == 2 && live.state.sliceSummary?.copies == 2 && live.document.isDocumentEdited)
        await live.window.settle()
        #expect(live.window.surface?.copies.count == 1)
        #expect(try await choose("undo:", in: live) == "Undo Paste Copy")
        #expect(live.state.copies == 1 && live.state.hasPart)
        #expect(try await choose("redo:", in: live) == "Redo Paste Copy")
        #expect(live.state.copies == 2)
    }

    @Test func typingInThePromptIsNotAChangeToTheDocument() async throws {
        let live = try await LiveWindow("block-claude")
        let design = try #require(live.document.undoManager)
        let text = try #require(live.window.views(PromptNSTextView.self).first)
        live.window.window.makeFirstResponder(text)
        #expect(text.undoManager == nil, "there is no second undo in the prompt")
        #expect(!design.canUndo && !live.document.isDocumentEdited)
        text.insertText("Make a block", replacementRange: text.selectedRange())
        text.deleteBackward(nil)
        await live.window.settle()
        #expect(live.window.model.draft == "Make a bloc")
        #expect(!design.canUndo && !design.canRedo && !live.document.isDocumentEdited)
    }

    /// The fields in the Design segment use the system's editor, which has an undo of its own.
    @Test func undoActsOnTheDesignWhileAParameterHasTheKeyboard() async throws {
        let live = try await LiveWindow("block-claude", layout: WindowLayout(segment: .design))
        try await live.turn(Self.firstPrompt)
        live.window.model.show(.design)
        await live.window.settle()
        let field = try #require(live.window.parameterFields.first)
        live.window.window.makeFirstResponder(field)
        let editor = try #require(live.window.window.firstResponder as? NSTextView)
        let before = editor.string, values = live.state.parameters
        editor.insertText("2", replacementRange: editor.selectedRange())
        await live.window.settle()
        #expect(live.document.undoManager?.undoMenuItemTitle == "Undo Agent Change", "typing alone is not a step")
        editor.insertNewline(nil)
        try await live.settle()
        #expect(live.state.parameters != values)

        let step = try #require(live.document.undoManager?.undoMenuItemTitle)
        #expect(step != "Undo Agent Change" && step != "Undo Typing")
        #expect(try await choose("undo:", in: live) == step)
        #expect(live.state.parameters == values && live.state.hasPart)
        #expect(field.stringValue == before)
    }

    @Test func theSourceGoesWithAnUndoneImportAndComesBackWithRedo() async throws {
        let live = try await LiveWindow("block-claude", layout: WindowLayout(segment: .design))
        let file = try Fixtures.temporaryFolder("import").appending(component: "knob.3mf")
        try Data("generated".utf8).write(to: file)
        await live.engines.first?.setImport(
            attribution: SourceAttribution(title: "Generated Knob", designer: "Test Designer", licence: "BY-NC-ND"),
            project: ProjectInfo(plates: [ProjectPlate(index: 1, objects: 1)], filaments: [ProjectFilament(slot: 1, name: "Generated PLA")], layerCommands: 0))
        func said(_ text: String) -> Bool { live.window.accessibleElements().contains { $0.name.contains(text) } }
        live.document.session.importModel(from: file)
        try await live.settle()
        #expect(live.window.model.source != nil && said("As its designer set them"))

        live.document.undoManager?.undo()
        try await live.settle()
        #expect(live.window.model.source == nil && !live.state.hasPart)
        #expect(!said("Test Designer") && !said("As its designer set them"))
        #expect(SharingWarning(for: live.state) != nil, "the document still holds the model")

        live.document.undoManager?.redo()
        try await live.settle()
        #expect(live.window.model.source?.designer == "Test Designer" && said("As its designer set them"))
    }

    @Test func goingBackToBeforeAnImportTakesItsSourceAway() async throws {
        let state = DesignFixtures.tray()
        let first = state.iterations[0], imported = Iteration(parent: state.iterations[2].id, kind: .imported, summary: "knob.3mf", codeHash: "x")
        let tweak = Iteration(parent: imported.id, kind: .tweak, summary: "WALL 2 → 3", codeHash: "y")
        let back = Iteration(parent: tweak.id, kind: .restore, summary: "Went back to #1", codeHash: first.codeHash, restoredFrom: first.id)
        let again = Iteration(parent: back.id, kind: .restore, summary: "Went back to #5", codeHash: "y", restoredFrom: tweak.id)
        state.iterations += [imported, tweak, back, again]
        state.source = SourceAttribution(designer: "Test Designer")
        let model = await TestWindow(state).model
        for (head, isShown) in [(imported, true), (tweak, true), (back, false), (again, true), (first, false)] {
            state.head = head.id
            #expect((model.source != nil) == isShown, "\(head.summary)")
        }
    }

    @Test func aValueThatDoesNotBuildIsSaidAndTakenBack() async throws {
        let live = try await LiveWindow("block-claude")
        try await live.turn(Self.firstPrompt)
        live.window.model.show(.design)
        await live.engines.first?.setDoesNotBuild("HEIGHT", at: 5)
        let height = try #require(live.state.parameters.first { $0.name == "HEIGHT" })
        live.window.model.set(height, to: .number(5))
        try await live.settle()
        #expect(live.window.words().contains { $0.hasPrefix("This value does not build. ") })
        #expect(live.window.words().contains("Status: This value does not build"))
        #expect(live.state.size == [40, 20, 10])
        live.window.model.set(height, to: height.value)
        try await live.settle()
        #expect(!live.window.words().contains { $0.hasPrefix("This value does not build") })
        #expect(live.state.iterations.count == 1)
    }

    @Test func anEarlierIterationIsShownWithItsOwnFiguresAndValues() async throws {
        let live = try await LiveWindow("block-claude")
        let model = live.window.model
        try await live.turn(Self.firstPrompt)
        let length = try #require(live.state.parameters.first { $0.name == "LENGTH" })
        model.set(length, to: .number(50.8))
        try await live.settle()
        model.show(.design)
        await live.window.settle()
        let now = live.window.words()
        #expect(live.state.iterations.count == 2 )
        let figures = live.state.iterations.map { $0.metrics!.slice!.timeText }
        #expect(figures[0] != figures[1] && now.contains { $0.contains(figures[1]) })

        model.show(live.state.iterations[0].id)
        await live.window.settle()
        let fields = live.window.parameterFields.map(\.stringValue)
        #expect(fields.first == "1.575", "the length it had, not the length now")
        let earlier = live.window.words().filter { !$0.hasPrefix("Status:") }
        #expect(earlier.contains { $0.contains(figures[0]) } && !earlier.contains { $0.contains(figures[1]) })
        #expect(earlier.contains("Locked while you look at an earlier iteration."))
        // Its faces are not the design's, so a click on it selects nothing and changes no segment.
        model.show(.conversation)
        model.pick(FacePick(face: 5))
        #expect(model.layout.segment == .conversation && !model.isEnabled(.nextFace))

        model.perform(.returnToCurrent)
        await live.window.settle()
        #expect(live.window.surface?.mesh == live.state.mesh && live.state.size == [50.8, 20, 10])
    }

    @Test func aPartThatOutgrowsTheViewIsFittedOnceTheControlIsStill() async throws {
        // With the sidebar open from the start: the second iteration would open it, which fits anew.
        let live = try await LiveWindow("block-claude", layout: WindowLayout(sidebarShown: true))
        try await live.turn(Self.firstPrompt)
        let surface = try #require(live.window.surface)
        let near = surface.camera.distance
        let length = try #require(live.state.parameters.first { $0.name == "LENGTH" })
        live.window.model.set(length, to: .number(45))
        try await live.settle()
        #expect(surface.camera.distance == near, "a small change leaves the camera alone")
        live.window.model.set(length, to: .number(200))
        try await live.settle()
        #expect(surface.camera.distance > near * 2)
        live.document.undoManager?.undo()
        try await live.settle()
        #expect(surface.camera.distance < near * 1.5, "and back with undo")
    }

    @Test func goBackStopsAtTheFirstIteration() async throws {
        let live = try await LiveWindow("block-claude")
        try await live.turn(Self.firstPrompt)
        #expect(!live.window.model.isEnabled(.goBack))
        try await live.turn("Make the hole 8 mm.")
        #expect(live.window.model.isEnabled(.goBack))
        live.window.model.perform(.goBack)
        try await live.settle()
        // The third iteration has the first one's code: there is nothing before it.
        #expect(live.state.iterations.count == 3)
        #expect(!live.window.model.isEnabled(.goBack))
    }

    @Test func theAgentCanBeChangedBetweenTurns() async throws {
        let live = try await LiveWindow("block-claude", "block-codex")
        try await live.turn(Self.firstPrompt)
        live.window.model.perform(.useCodex)
        await live.window.settle()
        #expect(live.window.window.subtitle == "Codex")
        try await live.turn("Make the hole 8 mm.")
        #expect(live.window.words().contains { $0.hasPrefix("Switched to Codex.") })
        #expect(live.window.window.subtitle.hasPrefix("Codex"))
    }

    @Test func theControlsThatMoveTheSelectedFaceArePointedOut() async throws {
        let live = try await LiveWindow("block-claude")
        try await live.turn(Self.firstPrompt)
        // The fake engine says the first parameter moves the first two faces.
        live.window.model.pick(FacePick(face: 0))
        try await live.settle()
        #expect(live.state.selectionParameters == ["LENGTH"])
        #expect(live.window.words().contains("Length changes this face."))
        #expect(live.window.words().contains("Changes the selected face"))
        live.window.model.perform(.clearSelection)
        try await live.settle()
        #expect(!live.window.words().contains("Changes the selected face"))
    }

    /// The picture a scripted launch leaves behind shows what the window shows, not a fresh view
    /// of the part: turning the camera, selecting a face and changing the units all change it.
    @Test func thePictureOfALaunchFollowsTheView() async throws {
        let live = try await LiveWindow("block-claude")
        let controller = live.window.controller
        func partArea(of picture: CGImage? = nil) throws -> Picture {
            let whole = try picture ?? controller.picture(of: live.window.window)
            let scale = whole.width / 1280
            // Clear of the toolbar, the inspector and the caption.
            let part = try #require(whole.cropping(to: CGRect(x: 0, y: 60 * scale, width: 900 * scale, height: 600 * scale)))
            return try Picture(part, width: 900, height: 600)
        }
        try await live.turn(Self.firstPrompt)
        let fitted = try partArea()
        #expect(!fitted.isBlank)
        #expect(try partArea().pixelsDiffering(from: fitted, by: 24) == 0)

        live.window.model.perform(.viewTop)
        let top = try partArea()
        #expect(top.pixelsDiffering(from: fitted, by: 24) > 1000)
        live.state.selection = Selection(reference: FaceReference(label: "Top", description: "", signature: FaceSignature(type: "plane", vector: [5])), face: 5)
        await live.window.settle()
        let selected = try partArea()
        #expect(selected.pixelsDiffering(from: top, by: 24) > 10_000)
        live.state.units = .metric
        await live.window.settle()
        #expect(try partArea().pixelsDiffering(from: selected, by: 8) > 100, "the grid has other squares")

        // On screen the views are drawn in another window: the same ones, and they come back.
        let surface = try #require(live.window.surface), layers = surface.layer?.sublayers?.count, camera = surface.camera, metric = try partArea()
        let moved = try await controller.pictureFromScreen()
        #expect(try partArea(of: moved).pixelsDiffering(from: metric, by: 24) <= 10)
        #expect(live.window.surface === surface && surface.window === live.window.window && surface.camera == camera)
        #expect(live.window.window.toolbar != nil && live.window.window.frame.size == CGSize(width: 1280, height: 800))
        #expect(surface.layer?.sublayers?.count == layers, "nothing is left over the view")
    }
}

extension TestWindow {
    /// Everything the window tells assistive programs, which is everything it says in words.
    func words() -> Set<String> { Set(accessibleElements(in: window.contentView!.superview!).map(\.name)) }
}

/// A document's window that is never put on screen.
@MainActor final class LiveWindow {
    let window: TestWindow
    let document: SessionDocument
    private let made: Made
    /// Where the designs' working folders are.
    let folder: URL
    /// The first is the design's own; a second one rebuilds an earlier iteration to show it.
    var engines: [FakeEngine] { made.engines.withLock { $0 } }
    var state: DesignState { document.session.state }

    init(_ fixtures: String..., pace: Duration = .zero, layout: WindowLayout = WindowLayout()) async throws {
        let launcher = ScriptedAgentLauncher(try fixtures.map(Fixtures.scriptedSession), pace: pace)
        let made = Made()
        self.made = made
        folder = try Fixtures.temporaryFolder("live-window")
        let environment = SessionEnvironment(
            agents: launcher, makeEngine: { made.engine(for: $0) },
            template: DesignTemplate(code: "LENGTH = 40\nWIDTH = 20\nHEIGHT = 10\n", printerSettings: "", instructions: [:]),
            workingFolders: folder, units: { .imperial }, tweakPause: .milliseconds(30), designName: "block")
        document = SessionDocument(environment: environment)
        window = await TestWindow(document.session.state, actions: document.session, layout: layout)
        document.addWindowController(window.controller)
        document.session.start()
        try await settle()
    }

    private final class Made: Sendable {
        let engines = Mutex<[FakeEngine]>([])
        func engine(for design: DesignLocation) -> FakeEngine {
            let engine = FakeEngine(design: design)
            engines.withLock { $0.append(engine) }
            return engine
        }
    }

    /// Waits for the session, and then for the window to show what came of it.
    func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "the design did not get there")
            try await Task.sleep(for: .milliseconds(2))
        }
        await window.settle()
    }

    func settle() async throws { try await wait { !document.session.isBusy } }

    func turn(_ text: String) async throws {
        window.model.draft = text
        window.model.send()
        try await settle()
    }
}
