@testable import AgentKit
import Core
import Foundation
import TestSupport
import Testing

/// Which model an agent is asked to use, and where the list of them comes from. Stand-ins take the
/// agents' places, and answer as the agents' makers document.
@Suite(.timeLimit(.minutes(2))) struct ModelTests {
    private static let work = URL(filePath: "/work")

    // MARK: Claude

    /// How Claude Code is started: for its default, a chosen model, and back to its default.
    @Test(arguments: [(String?.none, false, [String]()), ("opus", false, ["opus"]), (nil, true, ["default"])])
    func claudeIsStartedWith(model: String?, returning: Bool, expected: [String]) async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"])
        var launch = LiveAgentSessionTests.launch(standIn, resuming: returning ? "earlier" : nil)
        (launch.model, launch.returnsToDefaultModel) = (model, returning)
        let session = try LiveAgentSessionTests.launcher(standIn).makeSession(launch)
        try await session.start()
        await session.close()
        let started = try standIn.started(), arguments = started["arguments"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(arguments.indices.filter { arguments[$0] == "--model" }.map { arguments[$0 + 1] } == expected)
        // Claude Code then fails the request and does not take it to another model.
        #expect(started["environment"]?["CLAUDE_CODE_DISABLE_MODEL_ACCESS_FALLBACK"]?.stringValue == (model == nil ? nil : "1"))
    }

    @Test(arguments: [(AgentEffort?.none, [String]()), (.xhigh, ["xhigh"])])
    func claudeIsToldHowHardToWorkOnlyIfThatWasChosen(effort: AgentEffort?, expected: [String]) async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"])
        var launch = LiveAgentSessionTests.launch(standIn)
        launch.effort = effort
        let session = try LiveAgentSessionTests.launcher(standIn).makeSession(launch)
        try await session.start()
        await session.close()
        let arguments = try standIn.started()["arguments"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(arguments.indices.filter { arguments[$0] == "--effort" }.map { arguments[$0 + 1] } == expected)
    }

    @Test func claudesListIsWhatItsProgramSaysWhenItStarts() async throws {
        let standIn = try StandInAgent(.claude, cases: ["start"])
        let models = try await LiveAgentSessionTests.launcher(standIn).models(of: .claude)
        #expect(models.prefix(4) == [
            AgentModel(id: "opus", name: "Opus 5.5"), AgentModel(id: "fable", name: "Fable 5.2"),
            AgentModel(id: "sonnet", name: "Sonnet 5.5"), AgentModel(id: "haiku", name: "Haiku 5.5"),
        ])
        #expect(!models.contains { $0.id == "default" }, "the app has its own entry for that")
        #expect(try standIn.received().map { $0["type"]?.stringValue } == ["control_request"], "it is sent no prompt")
        #expect(try !standIn.isRunning())
    }

    @Test func aModelClaudeCannotUseIsNamed() throws {
        func turn(_ model: String?) throws -> [AgentEvent] {
            var wire = ClaudeWire(workingFolder: Self.work, model: model)
            _ = wire.prompt("A box")
            let refused: JSONValue = ["type": "assistant", "error": "model_not_found", "message": ["content": [["type": "text", "text": "There's an issue"]]]]
            let result: JSONValue = ["type": "result", "subtype": "success", "is_error": true, "result": "There's an issue with the selected model (nope)."]
            return try wire.receive(refused.data()).events + wire.receive(result.data()).events
        }
        #expect(try turn("nope") == [.error(.rejected(model: "nope", by: .claude)), .turnFinished(TurnResult(status: .failed))])
        #expect(AgentFailure.rejected(model: "claude-opus-5-5", by: .claude).message.contains("the model Opus 5.5"))
        // The default is not something the person chose, so Claude's own words stand.
        #expect(try turn(nil).first == .error(AgentFailure(message: "There's an issue with the selected model (nope).")))
    }

    @Test func anotherModelAnsweringIsSaid() throws {
        var claude = ClaudeWire(workingFolder: Self.work, model: "opus")
        let switched: JSONValue = ["type": "system", "subtype": "model_refusal_fallback", "original_model": "a", "fallback_model": "b"]
        #expect(try claude.receive(switched.data()).events == [.modelSwitched(from: "a", to: "b")])
        var codex = CodexWire(.init(workingFolder: Self.work))
        let rerouted: JSONValue = ["method": "model/rerouted", "params": ["fromModel": "a", "toModel": "b"]]
        #expect(try codex.receive(rerouted.data()).events == [.modelSwitched(from: "a", to: "b")])
    }

    // MARK: Codex

    /// Two pages, as `model/list` answers. The second model is hidden, the third the default.
    private static let pages: [JSONValue] = [
        ["data": [["id": "large", "model": "large", "displayName": "Large"], ["id": "old", "model": "old", "displayName": "Old", "hidden": true]], "nextCursor": "more"],
        ["data": [["id": "usual", "model": "usual", "displayName": "Usual", "isDefault": true]], "nextCursor": nil],
    ]

    /// What Codex is sent once it has answered `initialize`, and how the start went if it failed.
    private func opening(_ options: CodexWire.Options) throws -> (sent: [JSONValue], start: WireStep.Start?) {
        var wire = CodexWire(options), sent: [JSONValue] = [], pages = Self.pages[...]
        var step = wire.receive(try JSONValue.object(["id": wire.open().messages[0]["id"]!, "result": [:]]).data())
        while true {
            sent += step.messages
            guard let last = step.messages.last, last["method"] == "model/list" else { return (sent, step.start) }
            let page = pages.popFirst()
            step = wire.receive(try JSONValue.object(["id": last["id"]!, "result": try #require(page)]).data())
        }
    }

    @Test func codexIsAskedForNoModelUnlessOneIsChosen() throws {
        let sent = try opening(.init(workingFolder: Self.work)).sent
        #expect(sent.map { $0["method"]?.stringValue } == ["initialized", "thread/start"])
        #expect(sent.last?["params"]?["model"] == nil)
    }

    @Test(arguments: [(nil, "thread/start"), ("earlier", "thread/resume")])
    func codexIsAskedForTheChosenModel(resuming: String?, method: String) throws {
        let sent = try opening(.init(workingFolder: Self.work, resumeThreadID: resuming, model: "old")).sent
        #expect(sent.map { $0["method"]?.stringValue } == ["initialized", "model/list", "model/list", method])
        #expect(sent[1]["params"]?["includeHidden"] == true)
        #expect(sent[2]["params"]?["cursor"] == "more")
        #expect(sent[3]["params"]?["model"] == "old")
    }

    @Test func codexGoesBackToItsDefault() throws {
        let sent = try opening(.init(workingFolder: Self.work, resumeThreadID: "earlier", returnsToDefaultModel: true)).sent
        #expect(sent.last?["method"] == "thread/resume" && sent.last?["params"]?["model"] == "usual")
    }

    @Test func aModelCodexDoesNotOfferStartsNothing() throws {
        let (sent, start) = try opening(.init(workingFolder: Self.work, resumeThreadID: "earlier", model: "nope"))
        #expect(!sent.contains { $0["method"]?.stringValue?.hasPrefix("thread/") == true })
        #expect(start == .failed(.rejected(model: "nope", by: .codex, sessionEnded: true)))
    }

    @Test func aProblemThatNamesTheChosenModelIsAboutIt() throws {
        let failed: JSONValue = ["method": "error", "params": ["willRetry": false, "error": ["message": "The model large is not supported."]]]
        for (model, rejected) in [("large", "large"), ("usual", nil), (nil, nil)] as [(String?, String?)] {
            var wire = CodexWire(.init(workingFolder: Self.work, model: model))
            #expect(try wire.receive(failed.data()).events == [.error(AgentFailure(message: "Codex: The model large is not supported.", rejectedModel: rejected))])
        }
    }

    /// A real child process that answers only these two requests, so that a thread would hang.
    @Test func codexsListComesFromItsProgram() async throws {
        let standIn = try StandInAgent(.codex, cases: [])
        let pages = try JSONValue.array(Self.pages).data()
        try pages.write(to: standIn.folder.appending(path: "pages.json"))
        try #"""
            #!/usr/bin/env python3
            import json, os, sys
            pages = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "pages.json")))
            for line in sys.stdin:
                asked = json.loads(line)
                if asked["method"] == "initialize":
                    print(json.dumps({"id": asked["id"], "result": {}}), flush=True)
                if asked["method"] == "model/list":
                    print(json.dumps({"id": asked["id"], "result": pages[1 if asked["params"].get("cursor") else 0]}), flush=True)
            """#.write(to: standIn.program, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standIn.program.path)
        let models = try await LiveAgentSessionTests.launcher(standIn).models(of: .codex)
        #expect(models.map(\.name) == ["Large", "Old", "Usual"])
        #expect(models.filter(\.isDefault).map(\.id) == ["usual"])
    }
}
