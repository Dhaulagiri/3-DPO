import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing

/// Choosing an agent's model, in Settings and in the request field.
@MainActor @Suite(.serialized) struct ModelMenuTests {
    private func models(_ ask: @escaping @Sendable (AgentKind) async throws -> [AgentModel]) -> (AgentModels, UserDefaults) {
        let defaults = UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.tests.\(UUID().uuidString)")!
        return (AgentModels(AgentModelSettings(defaults: defaults), ask: ask), defaults)
    }

    @Test func theListIsTheAgentsAndIsAskedForOnce() async {
        let asked = Asked()
        let (models, _) = models { await asked.note($0); return SetupFixtures.standInModels }
        #expect(models.choices(for: .claude, chosen: nil).isEmpty, "the app knows no model by itself")
        await models.load(.claude)
        await models.load(.claude)
        #expect(await asked.agents == [.claude])
        #expect(models.choices(for: .claude, chosen: "large").map(\.name) == ["Large 9.1", "Small 9.1"])
        // One the agent no longer lists stays in sight for a design that uses it.
        #expect(models.choices(for: .claude, chosen: "claude-opus-5-5").last?.name == "Opus 5.5")
        models.drop(.claude)
        await models.load(.claude)
        #expect(await asked.agents == [.claude, .claude])
    }

    @Test func aListThatCannotBeLoadedSaysWhy() async {
        let (models, _) = models { _ in throw AgentFailure(message: "Codex is not signed in for 3-DPO.") }
        await models.load(.codex)
        #expect(models.listing(of: .codex) == .failed("Codex is not signed in for 3-DPO."))
        #expect(models.choices(for: .codex, chosen: nil).isEmpty)
    }

    @Test func theChoiceForNewDesignsIsKept() {
        let (models, defaults) = models { _ in [] }
        #expect(models.forNewDesigns.isEmpty)
        models.chooseForNewDesigns("large", for: .codex)
        #expect(AgentModelSettings(defaults: defaults).all == [.codex: "large"])
        models.chooseForNewDesigns(nil, for: .codex)
        #expect(AgentModelSettings(defaults: defaults).all.isEmpty)
    }

    @Test func aModelThatIsNotListedYetCanBeTyped() async {
        let defaults = UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.tests.\(UUID().uuidString)")!
        let models = AgentModels(AgentModelSettings(defaults: defaults)) { _ in SetupFixtures.standInModels }
        await models.load(.claude)
        #expect(!models.addForNewDesigns(" ", for: .claude) && !models.addForNewDesigns("--effort max", for: .claude))
        #expect(models.addForNewDesigns(" claude-opus-5-6 ", for: .claude))
        models.choose(effort: .high)

        #expect(models.choices(for: .claude, chosen: nil).map(\.name) == ["Large 9.1", "Small 9.1", "Opus 5.6"], "designs that are open can use it too")
        #expect(models.choices(for: .codex, chosen: nil).isEmpty, "only the agent it was chosen for")
        #expect(AgentModelSettings(defaults: defaults).model(for: .claude) == "claude-opus-5-6")
        #expect(AgentModelSettings(defaults: defaults).effort == .high)
    }

    @Test func useDefaultPutsTheRequestBack() async {
        let state = DesignFixtures.tray()
        state.chosenModel = "large"
        state.rejectedModel = "large"
        state.transcript.append(TranscriptItem(.user(text: "Make it taller", selection: nil, attachments: [])))
        let window = await TestWindow(state)
        #expect(window.words().contains("Use the default model instead?"))
        #expect(Controls.press("Use Default", in: window.window))
        #expect(window.actions.calls == [.selectModel(nil)], "nothing is sent until the person sends it")
        #expect(window.model.draft == "Make it taller")
    }

    @Test func aChangeIsExplainedBeforeItIsMade() {
        #expect(ModelMenu.whatAChangeDoes == "A change applies from your next request. The conversation goes on.")
    }

    private actor Asked {
        var agents: [AgentKind] = []
        func note(_ agent: AgentKind) { agents.append(agent) }
    }
}
