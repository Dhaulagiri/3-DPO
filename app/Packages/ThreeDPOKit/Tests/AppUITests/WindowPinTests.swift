import AppKit
@testable import AppUI
import Core
import Session
import TestSupport
import Testing
@testable import Viewport

/// Pins in the window: placing, the list in the prompt field, sending, and what happens when the
/// part changes.
@MainActor @Suite(.serialized) struct WindowPinTests {
    private func model(_ state: DesignState = PinScenes.block()) -> (WindowModel, RecordingDesignActions) {
        let actions = RecordingDesignActions()
        return (WindowModel(state: state, actions: actions, layout: WindowLayout()), actions)
    }

    private func change(_ state: DesignState) {
        (state.mesh, state.size) = (MeshFixtures.box(size: [40, 24, 10]), [40, 24, 10])
    }

    // MARK: placing

    @Test func placingIsApartFromSelecting() {
        let (model, actions) = model()
        #expect(model.viewportPins.placing == nil)
        model.perform(.placePins)
        #expect(model.viewportPins.placing == .new && model.isOn(.placePins))
        model.viewportPins.onPlace(PinFixtures.picks[0])
        #expect(model.pins.list.map(\.pick) == [PinFixtures.picks[0]] && model.pins.selected == 1 && model.pins.noteWantsFocus)
        #expect(actions.calls.isEmpty, "no face is selected")
        #expect(model.pins.placing == .new, "and the next click places the next one")
        model.perform(.placePins)
        #expect(model.pins.placing == nil && model.pins.list.count == 1)
        model.pick(FacePick(face: 5))
        #expect(actions.calls == [.selectFace(FacePick(face: 5))] && model.pins.list.count == 1)
    }

    @Test func placingEndsAtTheLimit() {
        let (model, _) = model()
        model.togglePlacing()
        for _ in 0..<PinList.most { model.placePin(at: PinFixtures.picks[0]) }
        #expect(model.pins.list.isFull && model.pins.placing == nil && !model.isEnabled(.placePins))
        model.placePin(at: PinFixtures.picks[1])
        #expect(model.pins.list.count == 12)
    }

    @Test func pinsAreOnlyPlacedOnThePartAsItWillStay() {
        let changes: [(DesignState) -> Void] = [
            { $0.isTurnRunning = true }, { $0.previewing = UUID() }, { $0.pendingValues = ["HEIGHT": .number(3)] }, { $0.activity = Activity(.building, "") }, { $0.mesh = nil },
        ]
        for change in changes {
            let state = PinScenes.block(), (model, _) = model(state)
            model.togglePlacing()
            change(state)
            model.followPins()
            #expect(model.pins.placing == nil && !model.isEnabled(.placePins))
            model.placePin(at: PinFixtures.picks[0])
            #expect(model.pins.list.isEmpty)
        }
    }

    @Test func aPinIsMovedAndKeepsItsNumberAndNote() {
        let (model, _) = model()
        PinScenes.place(PinFixtures.three, in: model)
        model.select(pin: 2)
        #expect(model.title(.movePin) == "Move Pin 2")
        model.perform(.movePin)
        #expect(model.viewportPins.placing == .moving(2))
        model.viewportPins.onPlace(PinFixtures.picks[0])
        #expect(model.pins.placing == nil && model.pins.list.count == 3)
        #expect(model.pins.list.pin(2)?.pick == PinFixtures.picks[0] && model.pins.list.pin(2)?.note == PinFixtures.notes[1])
        model.viewportPins.onMove(3, PinFixtures.picks[1])
        #expect(model.pins.list.pin(3)?.pick == PinFixtures.picks[1] && model.pins.selected == 3)
    }

    @Test func wordsAboutARemovedPinAreMarked() async {
        let window = await TestWindow(PinScenes.block())
        PinScenes.place(PinFixtures.three, in: window.model)
        window.model.draft = "Make pin 2 deeper than pin 3"
        window.model.removePin(2)
        await window.settle()
        #expect(window.words().contains("Your words name pin 2, which you removed."))
        #expect(window.model.pins.list.map(\.number) == [1, 3], "pin 3 is still pin 3")
        window.model.placePin(at: PinFixtures.picks[1])
        #expect(window.model.pins.list.map(\.number) == [1, 3, 4])
    }

    @Test func aPinGoesOnTheSelectedFace() async throws {
        let state = PinScenes.block()
        state.selection = Selection(reference: FaceReference(label: "Flat face facing +Z", description: "", signature: FaceSignature(type: "plane", vector: [5])), face: 5)
        let window = await TestWindow(state)
        window.model.perform(.pinSelection)
        #expect(window.model.pins.list.map(\.pick) == [FacePick(face: 5, point: [0, 0, 10], normal: [0, 0, 1])])

        let model = await TestWindow(ReferenceImageTests.Scene.importedMeshWithPoint()).model
        #expect(model.isEnabled(.pinSelection))
        model.perform(.pinSelection)
        #expect(model.pins.list.map(\.point) == [[12, -8, 30]])
    }

    // MARK: the prompt field

    @Test func eachPinIsAChipThatIsSelectedAndRemoved() async throws {
        let window = await TestWindow(PinScenes.block())
        PinScenes.place(PinFixtures.three, in: window.model)
        await window.settle()
        let words = window.words()
        for text in ["Pin 1, on the flat face facing up: add a 0.2 in hole here", "Pin 2, on the flat face facing the front: thicker here", "Remove pin 3"] {
            #expect(words.contains(text), "\(text)")
        }
        #expect(!words.contains("Note for pin 2"))
        window.model.select(pin: 2, focusingNote: true)
        await window.settle()
        #expect(window.words().contains("Note for pin 2"))
        let editor = try #require(window.window.firstResponder as? NSTextView)
        #expect(editor.string == "thicker here", "the note has the keyboard")
        editor.insertText(" please", replacementRange: NSRange(location: 12, length: 0))
        await window.settle()
        #expect(window.model.pins.list.pin(2)?.note == "thicker here please")
        editor.insertText(String(repeating: "x", count: 400), replacementRange: NSRange(location: 0, length: 0))
        await window.settle()
        #expect(window.model.pins.list.pin(2)?.note.count == Pin.longestNote)
        #expect((window.window.firstResponder as? NSTextView)?.string.count == Pin.longestNote, "and shows no more than is kept")
        editor.insertNewline(nil)
        await window.settle()
        #expect(window.model.pins.selected == nil && window.window.firstResponder is PromptNSTextView)
    }

    @Test func returnInANoteGoesBackToThePartWhilePlacing() async throws {
        let window = await TestWindow(PinScenes.block())
        window.model.togglePlacing()
        await window.settle()
        #expect(window.window.firstResponder === window.surface)
        window.model.placePin(at: PinFixtures.picks[0])
        await window.settle()
        let editor = try #require(window.window.firstResponder as? NSTextView)
        editor.insertText("wider", replacementRange: editor.selectedRange())
        editor.insertNewline(nil)
        await window.settle()
        #expect(window.model.pins.list.map(\.note) == ["wider"] && window.window.firstResponder === window.surface)
    }

    @Test func sizesOfAPinFollowTheUnits() async {
        let window = await TestWindow(PinScenes.block())
        PinScenes.place(PinFixtures.three, in: window.model)
        window.model.select(pin: 1)
        await window.settle()
        #expect(window.model.spot(of: [-8, -1.5, 10]) == "at (-0.315, -0.059, 0.394) in")
        window.state.units = .metric
        #expect(window.model.spot(of: [-8, -1.5, 10]).hasSuffix(" mm"))
    }

    // MARK: sending

    @Test func pinsAloneAreARequest() throws {
        let (model, actions) = model()
        model.placePin(at: PinFixtures.picks[0])
        #expect(!model.canSend, "a pin without a note asks for nothing")
        model.setNote("wider", of: 1)
        #expect(model.canSend && model.isEnabled(.send))
        model.send()
        guard case .send(let prompt)? = actions.calls.first else { return #expect(Bool(false), "nothing was sent") }
        #expect(prompt.text.isEmpty && prompt.request == "Make the change noted at the pin." && prompt.pins.map(\.note) == ["wider"])
        let picture = try #require(prompt.pinPicture)
        #expect(NSImage(data: picture) != nil)
        #expect(model.pins.list.isEmpty && model.pins.placing == nil && !model.canSend)
        #expect(model.viewportPins.pins.isEmpty)
    }

    @Test func aRequestThatWasNotSentComesBackUnlessSomethingElseWasWritten() {
        let state = PinScenes.block(), (model, _) = model(state)
        state.returnedPrompt = ReturnedPrompt(PinFixtures.prompt)
        model.followPins()
        #expect(model.pins.list == PinFixtures.three && model.draft == "Three small changes, please.")
        model.removePin(1)
        model.followPins()
        #expect(model.pins.list.count == 2, "it comes back once")
        state.returnedPrompt = ReturnedPrompt(PinFixtures.prompt)
        model.followPins()
        #expect(model.pins.list.count == 2)
    }

    // MARK: when the part changes

    @Test func theUserIsAskedBeforeAChangeTakesThePinsOff() async throws {
        let window = await TestWindow(PinScenes.blockAfterPins())
        let model = window.model, height = Parameter(name: "HEIGHT", value: .number(10), kind: .length, unit: "mm", line: 1)
        var asked: [NSAlert] = [], answer: NSApplication.ModalResponse = .alertFirstButtonReturn
        model.askAboutPins = { alert, reply in asked.append(alert); reply(answer) }
        model.set(height, to: .number(12))
        #expect(asked.isEmpty && window.actions.calls.count == 1, "nothing to ask without pins")

        PinScenes.place(PinFixtures.list([(PinFixtures.picks[0], "wider")]), in: model)
        #expect(!model.set(height, to: .number(14)))
        for command in [Command.goBack] { model.perform(command) }
        model.restore(PinScenes.first)
        model.importModel(among: [URL(filePath: "/knob.stl")])
        (window.window as? DesignWindow)?.undo(nil)
        window.state.planIsWaiting = true
        model.goAhead()
        #expect(asked.count == 6 && window.actions.calls.count == 1, "each is asked about, and none is done")
        #expect(asked[0].messageText == "Take your pin off the part?" && asked[0].buttons.map(\.title) == ["Cancel", "Change the Part"])

        answer = .alertSecondButtonReturn
        #expect(model.set(height, to: .number(14)))
        model.set(height, to: .number(15))
        #expect(asked.count == 7, "a control that goes on moving does not ask again")
        #expect(window.actions.calls.suffix(2) == [.setParameter("HEIGHT", .number(14)), .setParameter("HEIGHT", .number(15))])
        #expect(model.pins.list.count == 1, "they stay until the part has changed")
    }

    @Test func aControlThatIsBeingDraggedAsksOnceAndTheLastValueCounts() {
        let (model, actions) = model(), height = Parameter(name: "HEIGHT", value: .number(10), kind: .length, unit: "mm", line: 1)
        PinScenes.place(PinFixtures.three, in: model)
        var replies: [@MainActor (NSApplication.ModalResponse) -> Void] = []
        model.askAboutPins = { replies.append($1) }
        for value in [11.0, 12, 13] { model.set(height, to: .number(value)) }
        #expect(replies.count == 1)
        replies[0](.alertSecondButtonReturn)
        #expect(actions.calls == [.setParameter("HEIGHT", .number(13))])
    }

    @Test func theNotesGoOnInTheMessageWhenThePartChanges() async {
        let window = await TestWindow(PinScenes.block())
        var said: [String] = []
        window.controller.announce = { said.append($0.text) }
        PinScenes.place(PinFixtures.three, in: window.model)
        window.model.draft = "Also a lid."
        // Another color is the same part.
        window.state.mesh = MeshFixtures.box(size: [40, 20, 10], bodies: [ViewportMesh.Body(label: "a", colour: "#FF0000")])
        await window.settle()
        #expect(window.model.pins.list.count == 3)
        change(window.state)
        await window.settle()
        #expect(window.model.pins.list.isEmpty)
        #expect(window.model.draft == """
            Also a lid.
            On the flat face facing up: add a 0.2 in hole here
            On the flat face facing the front: thicker here
            On the flat face facing the right: make this one like the other side
            """)
        #expect(said.last == "The part changed, so your 3 pins came off it. Their notes are in your message.")
        #expect(window.words().contains(said.last!))
    }

    @Test func lookingAtAnotherIterationLeavesThePinsWhereTheyAre() {
        let state = PinScenes.blockAfterPins(), (model, actions) = model(state)
        PinScenes.place(PinFixtures.list([(FacePick(face: 5, point: [0, 0, 10], normal: [0, 0, 1]), "wider")]), in: model)
        let now = state.mesh
        (state.previewing, state.mesh) = (PinScenes.first, MeshFixtures.box(size: [40, 20, 10]))
        model.followPins()
        #expect(model.pins.list.count == 1 && model.viewportPins.pins.map(\.isSent) == [true, true, true], "the earlier ones are shown")
        #expect(model.canSend)
        model.send()
        #expect(actions.calls.first == .preview(nil), "they are about the current part, which is gone back to")
        (state.previewing, state.mesh) = (nil, now)
        #expect(actions.calls.count == 2)
    }

    // MARK: an earlier request's pins

    @Test func anEarlierRequestsPinsAreShownAndNotChanged() async throws {
        let window = await TestWindow(PinScenes.blockSteppedBack()), model = window.model
        #expect(window.words().contains("3 pins from your request “Three small changes, please.”"))
        let shown = model.viewportPins
        #expect(shown.pins.map(\.number) == [1, 2, 3] && shown.pins.allSatisfy(\.isSent) && shown.placing == nil)
        #expect(!model.isEnabled(.movePin) && !model.isEnabled(.removePin) && !model.isEnabled(.placePins))
        model.perform(.nextPin)
        #expect(model.pins.selectedSent == 1 && model.pins.selected == nil)
        shown.onPlace(PinFixtures.picks[0])
        shown.onMove(1, PinFixtures.picks[1])
        #expect(model.pins.list.isEmpty && model.earlierRequest?.pinned?.pins == PinScenes.sent)
    }

    @Test func aMessagesPinsLeadToItsIteration() {
        let state = PinScenes.blockAfterPins(), (model, actions) = model(state)
        let item = state.transcript[3]
        #expect(model.earlierRequest == nil && model.canShowPins(of: item))
        model.showPins(of: item, selecting: 2)
        #expect(actions.calls == [.preview(PinScenes.first)])
        state.previewing = PinScenes.first
        #expect(model.earlierRequest?.id == item.id && model.pins.selectedSent == 2)
    }

    @Test func requestsOnOneIterationAreShownOneAtATime() {
        let state = PinScenes.blockSteppedBack(), (model, _) = model(state)
        let one = TranscriptItem(.user(text: "Is this strong enough?", selection: nil, attachments: []),
                                 pinned: PinnedRequest(iteration: PinScenes.first, pins: [PinScenes.sent[1]]))
        var unsent = one
        unsent.id = UUID()
        unsent.pinned?.pins[0].label = nil
        state.transcript.insert(contentsOf: [one, unsent], at: 3)
        #expect(model.earlierRequestPlace?.number == 2 && model.earlierRequestPlace?.count == 2, "the one that was never sent is left out")
        model.stepEarlierRequest(by: -1)
        #expect(model.earlierRequest?.id == one.id && model.viewportPins.pins.map(\.number) == [2])
        model.stepEarlierRequest(by: -1)
        #expect(model.earlierRequest?.id == one.id)
        // The answer changed nothing, so the pins can be looked at on the current part.
        (state.head, state.previewing) = (PinScenes.first, nil)
        #expect(model.earlierRequest?.id == one.id)
        model.closeEarlierRequest()
        #expect(model.earlierRequest == nil)
    }

    // MARK: from the click to the agent

    @Test func threePinsGoFromThePartToTheAgentAndComeOffThePartItMakes() async throws {
        let live = try await LiveWindow("block-claude-pins"), model = live.window.model
        try await live.turn("Make a block 40 x 20 x 10 mm.")
        let surface = try #require(live.window.surface), block = try #require(live.state.head)
        model.togglePlacing()
        await live.window.settle()
        for (pick, note) in zip(PinFixtures.picks, PinFixtures.notes) {
            surface.click(at: try #require(surface.project(SIMD3(pick.point!.map(Float.init)))))
            await live.window.settle()
            model.setNote(note, of: try #require(model.pins.selected))
        }
        #expect(model.pins.list.map(\.face) == [5, 2, 1] && live.state.selection == nil)
        #expect(surface.pins.pins.count == 3)
        model.send()
        try await live.settle()
        #expect(model.pins.list.isEmpty && surface.pins.pins.isEmpty && model.draft.isEmpty)
        #expect(live.state.iterations.count == 2)

        // What it was told to open is there.
        let pictures = FileManager.default.enumerator(at: live.folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.path.hasSuffix("/pins/request-1.png") }
        let picture = try #require(pictures?.first)
        #expect(pictures?.count == 1 && NSImage(contentsOf: picture) != nil)

        model.show(block)
        try await live.settle()
        #expect(model.earlierRequest?.pinned?.pins.map(\.note) == PinFixtures.notes && surface.pins.pins.allSatisfy(\.isSent) && surface.pins.pins.count == 3)
        model.perform(.returnToCurrent)
        try await live.settle()
        #expect(surface.pins.pins.isEmpty)
    }
}
