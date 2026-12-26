import Core
import Foundation
@testable import Session
import Synchronization
import TestSupport
import Testing

/// The model a design's agent works with: chosen, remembered, changed and turned down.
@MainActor
@Suite struct ModelChoiceTests {
    private func answers(_ said: String) throws -> ScriptedSession {
        try Script.session(turns: [[Script.started("s"), Script.say(said), Script.ended()]])
    }

    @Test func theDefaultAsksForNoModel() async throws {
        let bench = try Bench(scripts: [answers("One")])
        try await bench.turn("A block")
        #expect(bench.state.chosenModel == nil)
        #expect(bench.launcher.launches.map(\.model) == [nil])
        #expect(bench.launcher.launches.map(\.returnsToDefaultModel) == [false])
    }

    @Test func aChangeGoesOnWithTheSameConversationFromTheNextPrompt() async throws {
        let bench = try Bench("block-claude", scripts: [answers("Two"), answers("Three")])
        try await bench.turn(firstPrompt)
        let iterations = bench.iterations, session = bench.session.record.agentSessions[.claude]

        bench.session.selectModel("opus")
        #expect(bench.state.chosenModel == "opus" && bench.launcher.launches.count == 1, "nothing starts until there is a prompt")
        try await bench.turn("And now?")
        bench.session.selectModel(nil)
        try await bench.turn("And with the default?")

        let launches = bench.launcher.launches
        #expect(launches.map(\.model) == [nil, "opus", nil])
        #expect(launches[1].resumeSessionID == session)
        #expect(launches[2].resumeSessionID != nil)
        #expect(launches.map(\.returnsToDefaultModel) == [false, false, true])
        #expect(bench.iterations == iterations)
    }

    @Test func anotherEffortGoesOnWithTheSameConversationFromTheNextPrompt() async throws {
        let chosen = Mutex<AgentEffort?>(nil)
        let launcher = ScriptedAgentLauncher([try answers("One"), try answers("Two")])
        let bench = try Bench(folder: Fixtures.temporaryFolder("effort"), launcher: launcher, package: nil, record: nil, effort: { chosen.withLock { $0 } })
        try await bench.turn("A block")
        let session = bench.session.record.agentSessions[.claude]
        chosen.withLock { $0 = .high }
        try await bench.turn("Now better")

        #expect(bench.launcher.launches.map(\.effort) == [nil, .high])
        #expect(bench.launcher.launches[1].resumeSessionID == session)
    }

    @Test func theDocumentRemembersTheChoiceOfEachAgent() async throws {
        let bench = try Bench()
        bench.session.selectModel("opus")
        bench.session.selectAgent(.codex)
        #expect(bench.state.chosenModel == nil, "the other agent has its own")
        bench.session.selectModel("large")

        let again = try await bench.reopened()
        #expect(again.state.agent == .codex && again.state.chosenModel == "large")
        again.session.selectAgent(.claude)
        #expect(again.state.chosenModel == "opus")
    }

    @Test func aNewDesignStartsWithTheModelFromSettingsAndAnOldOneDoesNot() throws {
        let folder = try Fixtures.temporaryFolder("models")
        var environment = Bench.environment(in: folder, agents: ScriptedAgentLauncher([]), engines: Engines(faces: false))
        environment.models = { [.claude: "opus"] }
        let new = Session(package: Session.newDesign(in: environment), undoManager: UndoManager(), environment: environment)
        #expect(new.state.chosenModel == "opus")
        let bare = Data(#"{"workingFolder":"\#(UUID().uuidString)","designName":"block"}"#.utf8)
        let old = Session(
            package: Session.newDesign(in: environment), record: try JSONDecoder().decode(SessionRecord.self, from: bare),
            undoManager: UndoManager(), environment: environment)
        #expect(old.state.chosenModel == nil)
    }

    /// Turns a model down, before the conversation starts or in the middle of a turn.
    private struct PickyAgents: AgentLauncher {
        let inner: ScriptedAgentLauncher
        func makeSession(_ launch: AgentLaunch) throws -> any AgentSession {
            if launch.model == "nope" { throw AgentFailure.rejected(model: "nope", by: launch.kind, sessionEnded: true) }
            return try inner.makeSession(launch)
        }
    }

    @Test func aModelTurnedDownLosesNothingAndTheRequestGoesToNoOther() async throws {
        let first = try Bench("block-claude")
        try await first.turn(firstPrompt)
        let bench = try await first.reopened(scripts: [answers("Hello")]) { PickyAgents(inner: $0) }
        try await bench.settle()
        let iterations = bench.iterations, session = bench.session.record.agentSessions

        bench.session.selectModel("nope")
        try await bench.turn("Make it taller")
        #expect(bench.state.rejectedModel == "nope")
        #expect(bench.launcher.launches.isEmpty, "no other model was asked")
        #expect(bench.texts.last == "error: Claude cannot use the model Nope with your account. Your request was not answered, and it was not sent to another model.")
        #expect(bench.iterations == iterations && bench.session.record.agentSessions == session)

        bench.session.selectModel(nil)
        #expect(bench.state.rejectedModel == nil)
        try await bench.turn("Make it taller")
        #expect(bench.launcher.launches.map(\.resumeSessionID) == [session[.claude]])
        #expect(bench.texts.last == "assistant: Hello")
    }

    @Test func aModelTurnedDownDuringATurnIsOfferedAWayOut() async throws {
        let script = try Script.session(turns: [[Script.started("s"), .step(.event(.error(.rejected(model: "opus", by: .claude)))), Script.ended(.failed)]])
        let bench = try Bench(scripts: [script])
        bench.session.selectModel("opus")
        try await bench.turn("A block")
        #expect(bench.state.rejectedModel == "opus" && !bench.state.isTurnRunning)
    }

    @Test func anotherModelAnsweringIsSaidInTheConversation() async throws {
        let script = try Script.session(turns: [[Script.started("s"), .step(.event(.modelSwitched(from: "claude-opus-5-5", to: "claude-opus-5"))), Script.ended()]])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block")
        #expect(bench.notes == ["Claude had Opus 5 answer this request in place of Opus 5.5."])
    }
}
