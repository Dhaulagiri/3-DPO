import Core
import TestSupport
import Testing

@testable import AppUI

/// Which of the Design segment's sections are open.
@MainActor @Suite struct FoldingTests {
    private func model() -> WindowModel {
        WindowModel(state: DesignFixtures.tray(), actions: RecordingDesignActions(), layout: WindowLayout())
    }

    @Test func somethingWrongOpensASectionThatStartsFolded() {
        let model = model()
        #expect(!model.isOpen("checks", startsOpen: false, problem: nil))
        #expect(model.isOpen("checks", startsOpen: false, problem: "size fail"))
    }

    @Test func aSectionFoldedOverAProblemOpensForAnother() {
        let model = model()
        model.fold("checks", startsOpen: false, problem: "size fail")
        #expect(!model.isOpen("checks", startsOpen: false, problem: "size fail"))
        #expect(model.isOpen("checks", startsOpen: false, problem: "walls fail"))
        model.forget(problemIn: "checks")
        #expect(model.isOpen("checks", startsOpen: false, problem: "size fail"))
    }

    @Test func theChoiceIsKeptInTheLayout() {
        let model = model()
        model.fold("files", startsOpen: false, problem: nil)
        #expect(model.layout.openSections == ["files": true])
        model.fold("print", startsOpen: true, problem: nil)
        #expect(!model.isOpen("print", startsOpen: true, problem: nil))
    }
}
