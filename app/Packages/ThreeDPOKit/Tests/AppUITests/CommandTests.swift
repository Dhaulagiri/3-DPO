import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

@MainActor @Suite(.serialized) struct CommandTests {
    private func model(_ state: DesignState) -> (WindowModel, RecordingDesignActions) {
        let actions = RecordingDesignActions()
        return (WindowModel(state: state, actions: actions, layout: WindowLayout()), actions)
    }

    private func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { [$0] + ($0.submenu.map(items) ?? []) } }

    // MARK: the menu bar

    @Test func everyCommandIsInTheMenuBarOnce() {
        let commands = items(MainMenu.make()).compactMap { $0.representedObject as? String }
        #expect(commands.sorted() == Command.allCases.map(\.rawValue).sorted())
    }

    @Test func noTwoItemsShareAShortcut() {
        var seen: [String: String] = [:]
        for item in items(MainMenu.make()) where !item.keyEquivalent.isEmpty {
            let key = "\(item.keyEquivalentModifierMask.rawValue) \(item.keyEquivalent)"
            #expect(seen[key] == nil, "\(item.title) and \(seen[key] ?? "")")
            seen[key] = item.title
        }
        // Left for the document's own commands.
        for key in ["n", "o", "s", "w", "z", "p", "f"] {
            #expect(seen["\(NSEvent.ModifierFlags.command.rawValue) \(key)"] == nil)
        }
    }

    /// The system adds them to some menu bars and not to this one, so they are made here.
    @Test func fullScreenAndTabsAreInTheMenuBar() {
        let actions = items(MainMenu.make()).compactMap(\.action)
        for action in [#selector(NSWindow.toggleFullScreen(_:)), #selector(NSWindow.toggleTabBar(_:)), #selector(NSWindow.mergeAllWindows(_:)),
                       #selector(NSWindow.moveTabToNewWindow(_:)), #selector(NSWindow.selectNextTab(_:)), #selector(NSWindow.selectPreviousTab(_:))] {
            #expect(actions.count { $0 == action } == 1, "\(action)")
        }
    }

    @Test func documentItemsLeadTheirMenus() throws {
        let save = NSMenuItem(title: "Save…", action: nil, keyEquivalent: "s"), undo = NSMenuItem(title: "Undo", action: nil, keyEquivalent: "z")
        let bar = MainMenu.make(documentItems: [save], undoItems: [undo])
        #expect(bar.items.map(\.title) == ["3-DPO", "File", "Edit", "View", "Part", "Agent", "Window", "Help"])
        #expect(bar.item(withTitle: "File")?.submenu?.items.first === save)
        #expect(bar.item(withTitle: "Edit")?.submenu?.items.first === undo)
    }

    @Test func menuItemsAreCheckedAndPerformedByTheWindow() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let menu = items(MainMenu.make())
        func item(_ command: Command) -> NSMenuItem { menu.first { $0.representedObject as? String == command.rawValue }! }
        #expect(window.controller.validateMenuItem(item(.goBack)))
        #expect(!window.controller.validateMenuItem(item(.stop)))
        #expect(window.controller.validateMenuItem(item(.useClaude)) && item(.useClaude).state == .on)
        #expect(window.controller.validateMenuItem(item(.toggleInspector)) && item(.toggleInspector).title == "Hide Inspector")
        window.controller.performDesignCommand(item(.goBack))
        #expect(window.actions.calls == [.goBack])
    }

    // MARK: the toolbar

    @Test func toolbarIsCustomisableWithOneProminentAction() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let toolbar = try #require(window.window.toolbar)
        #expect(toolbar.allowsUserCustomization)
        #expect(toolbar.items.filter { $0.style == .prominent }.map(\.itemIdentifier.rawValue) == [Command.preparePrintFile.rawValue])
        let allowed = window.controller.toolbarAllowedItemIdentifiers(toolbar)
        #expect(Set(allowed).count == allowed.count)
        for identifier in allowed where Command(rawValue: identifier.rawValue) != nil {
            let item = try #require(window.controller.toolbar(toolbar, itemForItemIdentifier: identifier, willBeInsertedIntoToolbar: false))
            #expect(item.image != nil && !item.label.isEmpty)
        }
    }

    @Test func toolbarFollowsTheState() async throws {
        let window = await TestWindow(DesignFixtures.tray())
        let print = try #require(window.window.toolbar?.items.first { $0.itemIdentifier.rawValue == Command.preparePrintFile.rawValue })
        #expect(window.controller.validateToolbarItem(print))
        window.state.isTurnRunning = true
        window.state.agentModel = "next"
        await window.settle()
        #expect(!window.controller.validateToolbarItem(print))
        #expect(window.window.subtitle == "Claude · next")
    }

    @Test func subtitleSaysTheAgentsNameOnce() {
        #expect(AgentKind.claude.subtitle(model: nil) == "Claude")
        #expect(AgentKind.claude.subtitle(model: "claude") == "Claude")
        #expect(AgentKind.claude.subtitle(model: "claude-sonnet-5-5") == "Claude Sonnet 5.5")
        #expect(AgentKind.codex.subtitle(model: "gpt-6.3-astra") == "Codex · GPT-6.3 Astra")
        #expect(AgentKind.claude.subtitle(model: "claude-opus-4-20250514") == "Claude Opus 4")
        #expect(AgentKind.claude.subtitle(model: "somebody/else") == "Claude · somebody/else")
    }

    // MARK: rules

    @Test func printFileNeedsASoundCurrentPart() {
        #expect(model(DesignFixtures.tray()).0.isEnabled(.preparePrintFile))
        for state in [DesignFixtures.empty(), DesignFixtures.trayTurnRunning(), DesignFixtures.trayValueDoesNotBuild()] {
            #expect(!model(state).0.isEnabled(.preparePrintFile))
        }
        let failing = DesignFixtures.tray()
        failing.checks[0].status = .fail
        #expect(!model(failing).0.isEnabled(.preparePrintFile))
    }

    @Test func parametersAreLockedDuringATurn() {
        let wall = DesignFixtures.trayParameters[3]
        let (locked, lockedActions) = model(DesignFixtures.trayTurnRunning())
        locked.set(wall, to: .number(3))
        #expect(lockedActions.calls.isEmpty)
        let (free, freeActions) = model(DesignFixtures.tray())
        free.set(wall, to: wall.value)
        #expect(freeActions.calls.isEmpty)
        free.set(wall, to: .number(2.1))
        #expect(freeActions.calls == [.setParameter("WALL", .number(2.1))])
    }

    @Test func aValueThatDoesNotBuildCanBeTakenBack() {
        let (model, actions) = model(DesignFixtures.trayValueDoesNotBuild())
        let dividers = DesignFixtures.trayParameters[4]
        model.set(dividers, to: dividers.value)
        #expect(actions.calls == [.setParameter("DIVIDERS", .number(2))])
    }

    @Test func iterationsAreShownRestoredAndKept() {
        let state = DesignFixtures.tray()
        let (model, actions) = model(state)
        let ids = state.iterations.map(\.id)
        model.show(ids[2])
        #expect(actions.calls.isEmpty)
        #expect(!model.isEnabled(.restoreShown))
        model.show(ids[0])
        state.previewing = ids[0]
        #expect(model.isEnabled(.restoreShown) && !model.isEnabled(.goBack))
        model.perform(.restoreShown)
        #expect(model.title(.keepShown) == "Keep Iteration")
        model.perform(.keepShown)
        state.iterations[0].kept = true
        #expect(model.title(.keepShown) == "Stop Keeping Iteration")
        model.show(ids[2])
        #expect(actions.calls == [.preview(ids[0]), .restore(ids[0]), .setKept(true, ids[0]), .preview(nil)])
    }

    @Test func theOldestWaitingPermissionIsAnswered() {
        let (model, actions) = model(DesignFixtures.trayTurnRunning())
        model.perform(.deny)
        #expect(actions.calls == [.answer(permission: "p2", .deny)])
        #expect(!self.model(DesignFixtures.tray()).0.isEnabled(.allow))
    }

    // MARK: pointing at the part

    @Test func aClickTurnsToDesignAndAskingTurnsBack() {
        let (model, actions) = model(DesignFixtures.tray())
        let pick = FacePick(face: 5)
        model.pick(pick)
        #expect(model.layout.segment == .design)
        #expect(actions.calls == [.selectFace(pick)])
        model.layout.inspectorShown = false
        model.perform(.askAboutThis)
        #expect(model.layout.segment == .conversation && model.layout.inspectorShown && model.promptWantsFocus)
        model.pick(nil)
        #expect(model.layout.segment == .conversation)
    }

    @Test func aModelFileDroppedOnThePartIsImported() {
        let (model, actions) = model(DesignFixtures.empty())
        let stl = URL(filePath: "/part.STL")
        #expect(!model.importModel(among: [URL(filePath: "/notes.txt")]))
        #expect(model.importModel(among: [URL(filePath: "/notes.txt"), stl]))
        #expect(actions.calls == [.importModel(stl)])
        #expect(!self.model(DesignFixtures.trayTurnRunning()).0.importModel(among: [stl]))
    }
}
