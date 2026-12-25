import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

/// The prompt field in the real window, driven with real key events.
@MainActor @Suite(.serialized) struct PromptTests {
    private func prompt(_ window: TestWindow) throws -> PromptNSTextView {
        let text = try #require(window.views(PromptNSTextView.self).first)
        window.window.makeFirstResponder(text)
        return text
    }

    private func press(_ characters: String, code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], in text: NSTextView) throws {
        text.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: text.window!.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)))
    }

    @Test func returnSendsAndShiftReturnAddsALine() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let text = try prompt(window)
        text.insertText("Make it", replacementRange: text.selectedRange())
        try press("\r", code: 36, .shift, in: text)
        text.insertText("taller", replacementRange: text.selectedRange())
        #expect(window.model.draft == "Make it\ntaller")
        #expect(window.actions.calls.isEmpty)
        try press("\r", code: 36, in: text)
        #expect(window.actions.calls == [.send(Prompt("Make it\ntaller"))])
        await window.settle()
        #expect(text.string.isEmpty)
    }

    @Test func returnDuringATurnKeepsTheDraft() async throws {
        let window = await TestWindow(DesignFixtures.trayTurnRunning())
        let text = try prompt(window)
        text.insertText("And a lid", replacementRange: text.selectedRange())
        try press("\r", code: 36, in: text)
        #expect(window.actions.calls.isEmpty)
        #expect(window.model.draft == "And a lid")
    }

    @Test func atSignOffersTheParameters() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let text = try prompt(window)
        text.insertText("Make @wal", replacementRange: text.selectedRange())
        #expect(text.rangeForUserCompletion == NSRange(location: 5, length: 4))
        var index = 0
        #expect(text.completions(forPartialWordRange: text.rangeForUserCompletion, indexOfSelectedItem: &index) == ["@WALL"])
        text.insertCompletion("@WALL", forPartialWordRange: text.rangeForUserCompletion, movement: NSTextMovement.return.rawValue, isFinal: true)
        #expect(window.model.draft == "Make @WALL")
        // An address is not a reference.
        text.string = "me@wal"
        text.setSelectedRange(NSRange(location: 6, length: 0))
        #expect(text.rangeForUserCompletion.location != 2)
    }

    @Test func aNewDesignTakesPicturesWithThePromptReady() async throws {
        let window = await TestWindow(DesignFixtures.empty(), layout: WindowLayout(inspectorShown: false))
        let pictures = [URL(filePath: "/tmp/logo.png"), URL(filePath: "/tmp/sketch.jpg")]
        window.controller.take(pictures)
        await window.settle()
        #expect(window.model.attachments == pictures)
        #expect(window.model.layout.inspectorShown && window.model.layout.segment == .conversation)
        #expect(window.window.firstResponder is PromptNSTextView)
        #expect(window.actions.calls.isEmpty)
    }

    @Test func everyModelStartsItsOwnDesignAndPicturesShareTheLast() {
        let files = ["logo.png", "Knob.STL", "notes.txt", "sketch.jpg", "clip.3mf"].map { URL(filePath: "/tmp/\($0)") }
        #expect(DesignWindowController.newDesigns(from: files).map { $0.map(\.lastPathComponent) }
            == [["Knob.STL"], ["clip.3mf"], ["logo.png", "sketch.jpg"]])
        #expect(DesignWindowController.newDesigns(from: [files[2]]).isEmpty)
    }

    @Test func filesPutIntoTheTextAreAttached() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let text = try prompt(window)
        let file = URL(filePath: "/sketch.png")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([file as NSURL])
        #expect(text.acceptableDragTypes.contains(.fileURL))
        #expect(text.attach(from: pasteboard))
        #expect(text.attach(from: pasteboard))
        #expect(window.model.attachments == [file])
        window.model.draft = "Like this"
        window.model.send()
        #expect(window.actions.calls == [.send(Prompt("Like this", attachments: [file]))])
        #expect(window.model.attachments.isEmpty)
    }

    @Test func aPictureDroppedOnThePartIsAttachedAndTheCursorGoesToThePrompt() async throws {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(inspectorShown: false, segment: .design))
        let logo = URL(filePath: "/logo.PNG")
        #expect(window.model.drop([logo]))
        #expect(window.model.attachments == [logo])
        #expect(window.model.layout.inspectorShown && window.model.layout.segment == .conversation)
        await window.settle()
        #expect(window.window.firstResponder is PromptNSTextView)
        #expect(window.actions.calls.isEmpty, "nothing is sent or imported")
    }

    @Test func aPictureDroppedOnTheEmptyWindowIsAttached() async throws {
        let window = await TestWindow(DesignFixtures.empty())
        let photo = URL(filePath: "/broken bracket.heic")
        #expect(window.model.drop([photo]))
        #expect(window.model.attachments == [photo])
        await window.settle()
        #expect(window.window.firstResponder is PromptNSTextView)
        // A picture goes with words: Send waits for them.
        #expect(!window.model.canSend)
        window.model.draft = "A keychain of this"
        window.model.send()
        #expect(window.actions.calls == [.send(Prompt("A keychain of this", attachments: [photo]))])
    }

    @Test func aModelDroppedOnThePartIsImportedAndNothingIsAttached() async throws {
        let window = await TestWindow(DesignFixtures.empty())
        let stl = URL(filePath: "/part.stl")
        #expect(window.model.drop([stl]))
        #expect(window.actions.calls == [.importModel(stl)])
        #expect(window.model.attachments.isEmpty && !window.model.promptWantsFocus)
        #expect(!window.model.drop([URL(filePath: "/notes.txt")]), "a file that is neither is left alone")
        #expect(window.model.attachments.isEmpty)
    }

    /// Each file does what it would have done alone, and the rest are left out.
    @Test func aMixedDropImportsTheModelAndAttachesThePictures() async throws {
        let window = await TestWindow(DesignFixtures.empty())
        let (stl, sketch, notes) = (URL(filePath: "/part.3mf"), URL(filePath: "/sketch.jpg"), URL(filePath: "/notes.txt"))
        #expect(window.model.drop([notes, sketch, stl]))
        #expect(window.actions.calls == [.importModel(stl)])
        #expect(window.model.attachments == [sketch])
        await window.settle()
        #expect(window.window.firstResponder is PromptNSTextView)
    }

    @Test func aPictureDroppedDuringATurnWaitsForTheNextMessage() async throws {
        let window = await TestWindow(DesignFixtures.trayTurnRunning())
        let (stl, logo) = (URL(filePath: "/part.stl"), URL(filePath: "/logo.png"))
        #expect(window.model.drop([stl, logo]))
        #expect(window.actions.calls.isEmpty, "no model is imported while the agent works")
        #expect(window.model.attachments == [logo])
    }

    @Test func thePromptAsksWhatAPictureIsFor() async {
        let empty = await TestWindow(DesignFixtures.empty())
        #expect(empty.model.placeholder == "Describe a part…")
        empty.model.attach([URL(filePath: "/notes.txt")])
        #expect(empty.model.placeholder == "Describe a part…", "only a picture changes it")
        empty.model.attach([URL(filePath: "/logo.png")])
        #expect(empty.model.placeholder == "Say what to make from the picture…")
        empty.model.attach([URL(filePath: "/logo.svg")])
        #expect(empty.model.placeholder == "Say what to make from the pictures…")

        let tray = await TestWindow(DesignFixtures.tray())
        #expect(tray.model.placeholder == "Ask for a change…")
        tray.model.attach([URL(filePath: "/photo.jpeg")])
        #expect(tray.model.placeholder == "Say what to do with the picture…")
    }

    @Test func askAboutThisPutsTheCursorInThePrompt() async throws {
        let window = await TestWindow(DesignFixtures.trayWithSelection(), layout: WindowLayout(inspectorShown: false, segment: .design))
        window.model.perform(.askAboutThis)
        await window.settle()
        #expect(window.window.firstResponder is PromptNSTextView)
        #expect(!window.model.promptWantsFocus)
    }

    @Test func aPlanIsCarriedOutOnlyWhenTheUserSaysSo() async {
        let window = await TestWindow(DesignFixtures.tray())
        let model = window.model
        model.planFirst = true
        model.draft = "Add a lid"
        model.send()
        window.state.isTurnRunning = true
        #expect(!model.canGoAhead)
        window.state.isTurnRunning = false
        #expect(!model.canGoAhead, "only the design knows whether there is a plan")
        window.state.planIsWaiting = true
        #expect(model.canGoAhead && model.planFirst)
        model.goAhead()
        window.state.planIsWaiting = false
        #expect(window.actions.calls == [.send(Prompt("Add a lid", planFirst: true)), .send(Prompt("Go ahead with this plan."))])
        #expect(!model.canGoAhead && !model.planFirst)
    }

    /// The state is saved with the document, so a plan still waits when the document is opened again.
    @Test func aPlanFromBeforeTheWindowOpenedIsStillOffered() async {
        let state = DesignFixtures.tray()
        state.planIsWaiting = true
        let window = await TestWindow(state)
        #expect(window.words().contains("Go Ahead"))
        window.model.perform(.goAhead)
        #expect(window.actions.calls == [.send(Prompt("Go ahead with this plan."))])
    }

    @Test func disclosureNamesWhoGetsWhat() {
        #expect(EmptyConversation.disclosure(for: .claude).contains("Anthropic"))
        #expect(EmptyConversation.disclosure(for: .codex).contains("OpenAI"))
        for agent in AgentKind.allCases {
            for sent in ["messages", "code", "build results", "your own account", "counts against your plan"] {
                #expect(EmptyConversation.disclosure(for: agent).contains(sent))
            }
        }
    }
}
