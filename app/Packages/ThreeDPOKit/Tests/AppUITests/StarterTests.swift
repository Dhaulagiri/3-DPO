import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

/// The ready-made designs a window without a part offers.
@MainActor @Suite(.serialized) struct StarterTests {
    /// The toolkit's own, with their pictures as they are in this repository.
    static let all: [StarterDesign] = {
        var repository = URL(filePath: #filePath)
        for _ in 0..<6 { repository.deleteLastPathComponent() }
        let folder = repository.appending(path: "src/threedpo/starters")
        let names = [("tray", "Parts tray"), ("hook", "Wall hook"), ("clip", "Cable clip"), ("tag", "Name tag"), ("box", "Box with a lid")]
        return names.map { id, name in
            StarterDesign(id: id, name: name, code: "", picture: (try? Data(contentsOf: folder.appending(components: id, "picture.png"))) ?? Data())
        }
    }()

    static func empty() -> DesignState {
        let state = DesignFixtures.empty()
        state.starters = all
        return state
    }

    /// The cards, as assistive programs find them.
    private func cards(in window: TestWindow) -> [TestWindow.Element] {
        let names = Set(Self.all.map(\.name))
        return window.accessibleElements().filter { $0.role == "AXButton" && names.contains($0.name) }
    }

    @Test func eachIsAButtonWithItsName() async {
        let window = await TestWindow(Self.empty())
        #expect(Self.all.allSatisfy { NSImage(data: $0.picture) != nil })
        #expect(cards(in: window).map(\.name) == Self.all.map(\.name))
    }

    @Test func pressingOneOpensItAndShowsItsControls() async {
        let window = await TestWindow(Self.empty())
        #expect(window.model.layout.segment == .conversation)
        #expect(Controls.press("Wall hook", in: window.window))
        await window.settle()
        #expect(window.actions.calls == [.openStarter("hook")])
        #expect(window.model.layout.segment == .design && window.model.layout.inspectorShown)
    }

    @Test func theyAreOfferedOnlyWhereTheyCanBeOpened() async {
        #expect(cards(in: await TestWindow(DesignFixtures.empty())).isEmpty, "the toolkit gave none")
        let tray = DesignFixtures.tray()
        tray.starters = Self.all
        let changes: [(DesignState) -> Void] = [
            { $0.isTurnRunning = true }, { $0.activity = Activity(.building, "Opening Wall hook…") }, { $0.buildError = "ValueError: no" },
        ]
        let states = [tray] + changes.map { change in
            let state = Self.empty()
            change(state)
            return state
        }
        for state in states {
            let window = await TestWindow(state)
            #expect(cards(in: window).isEmpty)
            window.model.open(Self.all[0])
            #expect(window.actions.calls.isEmpty)
        }
    }

    /// In the smallest window, and in one whose inspector leaves the part as little as it can.
    @Test(arguments: [WindowLayout.defaultInspectorWidth, 520])
    func allOfThemAreInSightInTheSmallestWindow(inspector: Double) async throws {
        let window = await TestWindow(Self.empty(), layout: WindowLayout(inspectorWidth: inspector), size: WindowLayout.minimumContentSize)
        let found = cards(in: window)
        #expect(found.count == Self.all.count)
        let part = window.controller.panes.partItem.viewController.view
        let free = window.window.convertToScreen(part.convert(part.safeAreaRect, to: nil))
        for card in found { #expect(free.contains(card.frame), "\(card.name) at \(card.frame) in \(free)") }
    }
}
