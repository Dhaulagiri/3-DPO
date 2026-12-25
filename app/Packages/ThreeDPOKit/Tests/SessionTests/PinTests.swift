import Core
import Foundation
import TestSupport
import Testing

@testable import Session

/// Notes at spots on the part, from the prompt to the agent and into the document.
@MainActor
@Suite struct PinTests {
    static let axes = "Positions and distances are in millimetres, in the design’s own coordinates: left is -X, right +X, front -Y, back +Y, bottom -Z and top +Z."
    /// The three pins as the agent is given them, with the fake engine's descriptions.
    static let threeBlocks = """
        The user put 3 numbered pins on the part in the 3D view, each with a note. \(axes)

        Pin 1
        Note: add a 0.2 in hole here
        - face #5 of 6, the flat face on the top of the box
        - position (-8.00, -1.50, 10.00) mm, where the surface is facing +Z
        - 12.00 mm from the left edge and 8.50 mm from the front edge of this face

        Pin 2
        Note: thicker here
        - face #2 of 6, the flat face on the front of the box
        - position (15.00, -10.00, 2.00) mm, where the surface is facing -Y
        - 5.00 mm from the right edge and 2.00 mm from the bottom edge of this face

        Pin 3
        Note: make this one like the other side
        - face #1 of 6, the flat face on the right of the box
        - position (20.00, -6.00, 7.00) mm, where the surface is facing +X
        - 4.00 mm from the front edge and 3.00 mm from the top edge of this face
        """

    /// A block, and a turn to answer the pins with.
    private func bench(_ agent: String = "claude") async throws -> Bench {
        let bench = try Bench("block-\(agent)-pins")
        if agent == "codex" { bench.session.selectAgent(.codex) }
        try await bench.turn("Make a block 40 x 20 x 10 mm.")
        return bench
    }

    private func send(_ prompt: Prompt, on bench: Bench) async throws {
        bench.session.send(prompt)
        try await bench.settle()
    }

    // MARK: what the agent is sent

    @Test(arguments: ["claude", "codex"]) func threePinsArriveAsThreeNumberedNotes(_ agent: String) async throws {
        let bench = try await bench(agent)
        try await send(PinFixtures.prompt, on: bench)

        #expect(bench.state.returnedPrompt == nil)
        #expect(await bench.sent().last == "Three small changes, please.\n\n" + Self.threeBlocks)
        #expect(bench.iterations.count == 2)
        #expect(bench.texts.last?.contains("**Pin 3:** not changed.") == true)
    }

    @Test func aPromptWithoutPinsIsSentAsItAlwaysWas() async throws {
        let bench = try await bench()
        try await send(Prompt("Make it taller.", pinPicture: Bench.onePixel), on: bench)

        #expect(await bench.sent().last == "Make it taller.")
        #expect(bench.package.transcript.allSatisfy { $0.pinned == nil })
        #expect(await !bench.engine.calls.contains("spot"))
    }

    @Test func theAgentIsToldTheSidesByTheFrontTheDesignMarks() {
        #expect(AgentText.pins([], picture: nil, front: nil).contains(Self.axes))
        #expect(AgentText.pins([], picture: nil, front: .minusY).contains(Self.axes))
        #expect(AgentText.pins([], picture: nil, front: .plusX).contains("left is -Y, right +Y, front +X, back -X, bottom -Z and top +Z."))
    }

    @Test func onePinWithOnlyItsNote() async throws {
        let bench = try await bench()
        try await send(Prompt("", pins: PinFixtures.list([(PinFixtures.picks[1], "thicker here")])), on: bench)

        #expect(await bench.sent().last == """
            Make the change noted at the pin.

            The user put a numbered pin on the part in the 3D view, with a note. \(Self.axes)

            Pin 1
            Note: thicker here
            - face #2 of 6, the flat face on the front of the box
            - position (15.00, -10.00, 2.00) mm, where the surface is facing -Y
            - 5.00 mm from the right edge and 2.00 mm from the bottom edge of this face
            """)
        #expect(bench.head?.summary == "Make the change noted at the pin.")
    }

    @Test func pinsComeAfterTheSelectedFaceAndBeforeTheFilesAndHaveAPicture() async throws {
        let bench = try await bench()
        bench.session.selectFace(FacePick(face: 4))
        try await bench.settle()
        let file = bench.folder.appending(component: "sketch.txt")
        try Data("a sketch".utf8).write(to: file)
        let pins = PinFixtures.list([(PinFixtures.picks[0], "")])
        try await send(Prompt("Drill at pin 1.", attachments: [file], planFirst: true, pins: pins, pinPicture: Bench.onePixel), on: bench)

        let sent = try #require(await bench.sent().last)
        #expect(sent.components(separatedBy: "\n\n") == [
            "Drill at pin 1.",
            "Selected face (the user clicked it in the 3D view; “this” refers to it):\nA flat face on the bottom of the box.",
            "The user put a numbered pin on the part in the 3D view, with a note. \(Self.axes)",
            """
            Pin 1
            Note: (none)
            - face #5 of 6, the flat face on the top of the box
            - position (-8.00, -1.50, 10.00) mm, where the surface is facing +Z
            - 12.00 mm from the left edge and 8.50 mm from the front edge of this face
            """,
            "The picture ./pins/request-1.png shows the part with the pins on it, from as many sides as it takes to see them all. Open it before you change anything.",
            "Attached files, which you can open with Read: ./attachments/sketch.txt",
            "Plan first: say what you would do and how, and change nothing yet. Do not edit the design or call the build tool until the user tells you to go ahead.",
        ])
        #expect(try Data(contentsOf: bench.workingFolder.appending(path: "pins/request-1.png")) == Bench.onePixel)
    }

    @Test func eachRequestsPictureHasItsOwnName() throws {
        let folder = WorkingFolder(design: DesignLocation(workingFolder: try Fixtures.temporaryFolder("pins"), name: "block"))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        #expect(try folder.write(pinPicture: Data("one".utf8)) == "./pins/request-1.png")
        #expect(try folder.write(pinPicture: Data("one".utf8)) == "./pins/request-2.png")
    }

    // MARK: what the conversation keeps

    @Test func theConversationKeepsThePinsWithTheIterationTheyWerePutOn() async throws {
        let bench = try await bench()
        let block = try #require(bench.head?.id)
        try await send(PinFixtures.prompt, on: bench)

        let again = try await bench.reopened()
        try await again.settle()
        let item = try #require(again.state.requestsPinned(to: block).first)
        #expect(again.state.requestsPinned(to: try #require(again.head?.id)).isEmpty, "they are not carried over to the part made from them")
        #expect(item.kind == .user(text: "Three small changes, please.", selection: nil, attachments: []))
        #expect(item.pinned == PinnedRequest(iteration: block, pins: [
            SentPin(number: 1, note: PinFixtures.notes[0], point: [-8, -1.5, 10], normal: [0, 0, 1],
                    label: "Flat face on the top", signature: FaceSignature(type: "plane", vector: [5])),
            SentPin(number: 2, note: PinFixtures.notes[1], point: [15, -10, 2], normal: [0, -1, 0],
                    label: "Flat face on the front", signature: FaceSignature(type: "plane", vector: [2])),
            SentPin(number: 3, note: PinFixtures.notes[2], point: [20, -6, 7], normal: [1, 0, 0],
                    label: "Flat face on the right", signature: FaceSignature(type: "plane", vector: [1])),
        ]))
    }

    @Test func aParameterChangeStillOnItsWayIsTheIterationThePinsAreOn() async throws {
        let bench = try await bench()
        bench.session.setParameter("LENGTH", to: .number(44))
        try await bench.wait("the part to follow the control") { bench.state.size == [44, 20, 10] }
        try await send(Prompt("Drill here.", pins: PinFixtures.list([(PinFixtures.picks[0], "")])), on: bench)

        #expect(bench.iterations.map(\.kind) == [.agent, .tweak, .agent])
        #expect(bench.state.requestsPinned(to: bench.iterations[1].id).count == 1)
        #expect(await bench.sent().last?.contains("- 14.00 mm from the left edge and 8.50 mm from the front edge") == true)
    }

    // MARK: pins that cannot be sent

    @Test func aPinThatIsNoLongerOnThePartStopsTheRequest() async throws {
        let bench = try await bench()
        try await bench.set("HEIGHT", to: 14)
        try await send(PinFixtures.prompt, on: bench)

        #expect(await bench.sent().count == 1, "the agent hears nothing of it")
        #expect(bench.texts.last == "error: Pin 1 is no longer on the part, because the part has changed since. The request was not sent. Move the pin onto the part and send it again.")
        #expect(bench.state.activity.phase == .failed && !bench.state.isTurnRunning)
        #expect(bench.iterations.count == 2)
        // What was written is still there to be sent again.
        #expect(bench.package.transcript.last(where: \.isFromUser)?.pinned?.pins.map(\.note) == PinFixtures.notes)
        #expect(bench.state.returnedPrompt?.prompt == PinFixtures.prompt, "the window can put it back in the prompt field")
    }

    @Test func pinsThatNoModelAnsweredComeBack() async throws {
        let first = try await bench()
        let refusal = try Script.session(turns: [[Script.started("s"), .step(.event(.error(.rejected(model: "opus", by: .claude)))), Script.ended(.failed)]])
        let bench = try await first.reopened(scripts: [refusal])
        try await bench.settle()
        bench.session.selectModel("opus")
        try await send(PinFixtures.prompt, on: bench)
        #expect(bench.state.rejectedModel == "opus" && !bench.state.isTurnRunning)
        #expect(bench.state.returnedPrompt?.prompt == PinFixtures.prompt)
    }

    @Test func pinsOnAnEarlierIterationAreNotSent() async throws {
        let bench = try await bench()
        try await bench.set("HEIGHT", to: 14)
        let earlier = bench.iterations[0].id
        bench.session.preview(earlier)
        try await bench.settle()
        try await send(PinFixtures.prompt, on: bench)

        #expect(await bench.sent().count == 1)
        #expect(bench.texts.last?.hasPrefix("error: The pins are on an earlier iteration, and only the current part can be changed.") == true)
        #expect(bench.state.requestsPinned(to: earlier).count == 1)
        #expect(bench.state.previewing == earlier)
        #expect(bench.state.returnedPrompt?.prompt == PinFixtures.prompt)
    }

    @Test func aRequestStoppedBeforeTheAgentHasItIsNotSent() async throws {
        let bench = try await bench()
        bench.session.send(PinFixtures.prompt)
        bench.session.stop()
        try await bench.settle()

        #expect(await bench.sent().count == 1)
        #expect(bench.texts.last == "note: Stopped.")
        #expect(await !bench.engine.calls.contains("spot"))
    }

    @Test func severalLostPinsAreNamedTogether() {
        #expect(PinProblem.notOnThePart([1, 3, 4]).localizedDescription
            == "Pins 1, 3, and 4 are no longer on the part, because the part has changed since. The request was not sent. Move the pins onto the part and send it again.")
    }

    @Test func aPinOnAnImportedModelHasItsPlaceInTheBoundingBox() async throws {
        let bench = try Bench(scripts: [Script.session(turns: [[Script.started("s"), Script.say("Done."), Script.ended()]])])
        let file = bench.folder.appending(component: "knob.stl")
        try Data("solid\nendsolid\n".utf8).write(to: file)
        bench.session.importModel(from: file)
        try await bench.settle()
        try await send(Prompt("Drill here.", pins: PinFixtures.list([(FacePick(face: 0, point: [5, 0, 10], normal: [0, 0, 1]), "0.2 in")])), on: bench)

        #expect(await bench.sent().last?.contains("""
            Pin 1
            Note: 0.2 in
            - a point on the surface of an imported mesh
            - position (5.00, 0.00, 10.00) mm
            - from the sides of the model's bounding box: 20.00 mm from the left and 10.00 mm from the right, 10.00 mm from the front and 10.00 mm from the back, 10.00 mm from the bottom and 0.00 mm from the top
            """) == true)
        #expect(bench.package.transcript.last { $0.pinned != nil }?.pinned?.pins[0].signature?.isPoint == true)
    }
}
