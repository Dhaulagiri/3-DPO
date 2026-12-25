import Core
import DesignDocument
import Foundation
import TestSupport
import Testing

@testable import Session

/// The clicked face: described once, and found again in every part built after it.
@MainActor
@Suite struct SelectionTests {
    /// A block with a hole, then the same block without it, then a turn that changes nothing.
    private func bench() throws -> Bench {
        try Bench(scripts: [Script.session(turns: [
            [Script.started("s"), Script.write(Script.block(hole: 6)), Script.build, Script.say("A block with a hole."), Script.ended()],
            [Script.write(Script.block()), Script.build, Script.say("The hole is gone."), Script.ended()],
            [Script.say("Nothing to do."), Script.ended()],
        ])], faces: true)
    }

    @Test func aSelectedFaceIsKeptAcrossARebuildThatRenumbersTheFaces() async throws {
        let bench = try bench()
        try await bench.turn("A block with a hole")
        let faces = try #require(bench.engines.all[0].faces)
        let top = try #require(await faces.number(of: "top"))

        bench.session.selectFace(FacePick(face: top))
        try await bench.settle()
        #expect(bench.state.selection?.face == top)
        #expect(bench.state.selection?.reference.label == "The top")
        #expect(bench.state.selection?.reference.signature.vector[2] == 10)

        // While the control moves, the face is found in each part as it is rebuilt.
        bench.session.setParameter("HEIGHT", to: .number(14))
        try await bench.wait("the part to follow the control") { bench.state.size == [40, 20, 14] }
        let moved = try #require(await faces.number(of: "top"))
        #expect(moved != top, "the test is only a test if the face's number changed")
        try await bench.wait("the selection to follow") { bench.state.selection?.face == moved }

        try await bench.settle()
        #expect(bench.iterations.count == 2)
        #expect(bench.state.selection?.face == moved)
        #expect(bench.state.selection?.reference.label == "The top")
        #expect(bench.state.selection?.reference.signature.vector[2] == 14, "it is described as it is now")

        // And it goes to the agent with the next prompt, described.
        try await bench.turn("Chamfer this")
        let sent = await bench.launcher.sessions[0].notes.compactMap { if case .prompt(let text) = $0 { text } else { nil } }.last
        #expect(sent?.contains("Selected face (the user clicked it in the 3D view; “this” refers to it):\nThe top of the block.") == true)
        guard case .user(_, let label, _) = bench.package.transcript.last(where: \.isFromUser)?.kind else { return }
        #expect(label == "The top")
    }

    @Test func aSelectionWhoseFaceIsGoneStaysWithNoFace() async throws {
        let bench = try bench()
        try await bench.turn("A block with a hole")
        let faces = try #require(bench.engines.all[0].faces)
        let hole = try #require(await faces.number(of: "hole"))
        bench.session.selectFace(FacePick(face: hole))
        try await bench.settle()
        #expect(bench.state.selection?.face == hole)

        try await bench.turn("Remove the hole")

        let selection = try #require(bench.state.selection, "it still says what was pointed at")
        #expect(selection.face == nil)
        #expect(selection.reference.label == "The hole")
        #expect(bench.state.selectionParameters.isEmpty)

        // A face that is not there is not described to the agent as if it were.
        try await bench.turn("And now?")
        let sent = await bench.launcher.sessions[0].notes.compactMap { if case .prompt(let text) = $0 { text } else { nil } }.last
        #expect(sent == "And now?")

        // Going back to the part that has the hole finds it again.
        try await bench.undoOnce()
        #expect(bench.state.selection?.face == (await faces.number(of: "hole")))
    }

    @Test func clearingTheSelection() async throws {
        let bench = try bench()
        try await bench.turn("A block with a hole")
        bench.session.selectFace(FacePick(face: 0))
        try await bench.settle()
        #expect(bench.state.selection != nil)
        bench.session.selectFace(nil)
        #expect(bench.state.selection == nil)
        try await bench.set("HEIGHT", to: 14)
        #expect(bench.state.selection == nil)
    }

    @Test func theParametersThatMoveTheSelectedFaceAreNamed() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.selectFace(FacePick(face: 5))
        try await bench.settle()
        #expect(bench.state.selection?.reference.label == "Flat face on the top")
        #expect(bench.state.selectionParameters == ["HEIGHT"])
        bench.session.selectFace(FacePick(face: 0))
        try await bench.settle()
        #expect(bench.state.selectionParameters == ["LENGTH"])
        bench.session.selectFace(nil)
        #expect(bench.state.selectionParameters.isEmpty)
    }

    @Test func theNewestClickWins() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.selectFace(FacePick(face: 1))
        bench.session.selectFace(FacePick(face: 4))
        try await bench.settle()
        #expect(bench.state.selection?.face == 4)
        #expect(await bench.engine.calls.filter { $0 == "describe" }.count == 1)
    }

    // MARK: is it the same face?

    private func flat(_ centre: [Double], normal: [Double] = [0, 0, 1]) -> FaceSignature {
        FaceSignature(type: "plane", vector: centre + [20] + normal + [0])
    }

    @Test func afterAParameterChangeAFaceMayHaveMovedALongWay() {
        let part: [Double] = [40, 20, 30]  // diagonal about 54 mm
        #expect(FaceMatch.isSameFace(flat([0, 0, 10]), flat([0, 0, 30]), partSize: part, sameCode: true))
        #expect(!FaceMatch.isSameFace(flat([0, 0, 10]), flat([0, 0, 40]), partSize: part, sameCode: true))
    }

    @Test func afterTheCodeChangedAFaceMustBeCloseToWhereItWas() {
        let part: [Double] = [40, 20, 30]
        #expect(FaceMatch.isSameFace(flat([0, 0, 10]), flat([0, 0, 16]), partSize: part, sameCode: false))
        #expect(!FaceMatch.isSameFace(flat([0, 0, 10]), flat([0, 0, 30]), partSize: part, sameCode: false))
        // On a very small part the limit does not shrink to nothing.
        #expect(FaceMatch.isSameFace(flat([0, 0, 1]), flat([0, 0, 2.5]), partSize: [3, 3, 3], sameCode: false))
    }

    @Test func aFaceThatPointsAnotherWayOrIsAnotherKindIsAnotherFace() {
        let part: [Double] = [40, 20, 30]
        #expect(!FaceMatch.isSameFace(flat([0, 0, 10]), flat([0, 0, 10], normal: [1, 0, 0]), partSize: part, sameCode: true))
        #expect(FaceMatch.isSameFace(flat([0, 0, 10]), flat([0, 0, 10], normal: [0, 0.5, 0.866]), partSize: part, sameCode: true))
        let round = FaceSignature(type: "cylinder", vector: [0, 0, 10, 20, 0, 0, 0, 3])
        #expect(!FaceMatch.isSameFace(flat([0, 0, 10]), round, partSize: part, sameCode: true))
        var wider = round
        wider.vector[7] = 4
        #expect(FaceMatch.isSameFace(round, wider, partSize: part, sameCode: false), "a hole that was widened is the same hole")
    }
}
