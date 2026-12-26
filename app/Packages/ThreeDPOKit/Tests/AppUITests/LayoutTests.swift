import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing
@testable import Viewport

/// Measures the real window's panes, laid out off screen.
@MainActor @Suite(.serialized) struct LayoutTests {
    /// The area between the panes, which the part has to itself, as a share of the content, which
    /// is the window below the toolbar.
    private func partShare(_ window: TestWindow) -> Double {
        let free = window.controller.panes.partItem.viewController.view.safeAreaRect
        let content = window.window.contentLayoutRect
        return free.width * free.height / (content.width * content.height)
    }

    private func width(_ item: NSSplitViewItem) -> Double { item.viewController.view.frame.width }

    @Test func partHasAtLeast70PercentAt1280x800() async {
        let window = await TestWindow(DesignFixtures.tray())
        #expect(window.controller.panes.sidebarItem.isCollapsed)
        #expect(window.window.contentLayoutRect.width == 1280)
        let share = partShare(window)
        print("Part's share of the content at 1280 × 800, sidebar hidden: \(share)")
        #expect(share >= 0.70)
        #expect(abs(share - (1280 - WindowLayout.defaultInspectorWidth) / 1280) < 0.002)
    }

    /// This Mac's screen clamps a window of 2048 × 1240, so what is checked is the arithmetic:
    /// the inspector keeps its width as the window grows, the part takes all the rest, and
    /// carrying that on to 2048 gives the share there.
    @Test func partTakesTheRestAt2048x1240() async {
        let small = await TestWindow(DesignFixtures.tray(), size: CGSize(width: 1000, height: 700))
        let large = await TestWindow(DesignFixtures.tray(), size: CGSize(width: 1280, height: 800))
        let inspector = width(large.controller.panes.inspectorItem)
        #expect(width(small.controller.panes.inspectorItem) == inspector)
        for window in [small, large] {
            let part = window.controller.panes.partItem.viewController.view.safeAreaRect
            #expect(abs(part.width + inspector - window.window.contentLayoutRect.width) <= 1)
            #expect(part.height == window.window.contentLayoutRect.height)
        }
        let share = (2048 - inspector) / 2048
        print("Part's share at 2048 × 1240, by arithmetic: \(share)")
        #expect(share >= 0.82)
        // With the sidebar at its widest as well, the part still has two thirds.
        #expect((2048 - inspector - WindowLayout.sidebarWidths.upperBound) / 2048 > 0.66)
    }

    /// Where something is that has a name for assistive programs, from the window's lower left.
    private func place(of name: String, in window: TestWindow) throws -> CGRect {
        let part = window.controller.panes.partItem.viewController.view
        return window.window.convertFromScreen(try #require(window.accessibleElements(in: part).first { $0.name.hasPrefix(name) }, "\(name)").frame)
    }

    /// With every pane shown and the window as small as it goes, and at sizes above that.
    @Test(arguments: [CGSize(width: 880, height: 560), CGSize(width: 1100, height: 700), CGSize(width: 1280, height: 800), CGSize(width: 1500, height: 900)],
          [DisplayUnits.imperial, .metric])
    func whatIsAlongTheBottomCoversNeitherThePartNorEachOther(size: CGSize, units: DisplayUnits) async throws {
        let state = DesignFixtures.trayWithSelection()
        state.units = units
        let window = await TestWindow(state, layout: WindowLayout(sidebarShown: true), size: size)
        let surface = try #require(window.surface), mesh = try #require(surface.mesh)
        let free = window.controller.panes.partItem.viewController.view.safeAreaRect
        let sizes = try place(of: "Overall size", in: window)
        // Left out where there is no room for them.
        let part = window.controller.panes.partItem.viewController.view
        let views = window.accessibleElements(in: part).contains { $0.name == Command.zoomToFit.title } ? try place(of: Command.zoomToFit.title, in: window) : nil
        #expect(views != nil || size.width < 900)
        let selected = try place(of: "Selected", in: window), clear = try place(of: "Clear Selection", in: window)
        let capsule = selected.union(clear)
        #expect(!capsule.intersects(sizes) && !(views.map(capsule.intersects) ?? false) && !(views.map(sizes.intersects) ?? false))
        for thing in [capsule, sizes] { #expect(thing.minX > free.minX && thing.maxX < free.maxX, "\(thing) in \(free)") }
        let top = max(capsule.maxY, sizes.maxY)
        for corner in mesh.positions {
            let at = try #require(surface.project(corner))
            #expect(at.y > top && at.x > free.minX && at.x < free.maxX && at.y < free.height)
        }
        // Selecting a face does not move the part.
        let camera = surface.camera
        state.selection = nil
        await window.settle()
        #expect(surface.camera == camera)
    }

    /// In the smallest window, where the whole of a name has no room.
    @Test(arguments: [("Flat face facing -Y", "Front face"), ("Flat face facing +Z", "Top face"), ("Flat face facing (0.707, 0.000, 0.707)", "Flat face"),
                      ("Cylindrical face, ⌀4.20 mm hole", "⌀0.165 in hole"), ("Conical face", "Conical face"), ("Point at (12.00, -8.00, 30.00) mm", "Point")])
    func theSelectedFacesNameIsShortenedAndNotCut(label: String, short: String) async throws {
        let state = DesignFixtures.trayWithSelection(), old = try #require(state.selection)
        let selection = Selection(reference: FaceReference(label: label, description: "", signature: old.reference.signature), face: old.face)
        state.selection = selection
        let window = await TestWindow(state, layout: WindowLayout(sidebarShown: true), size: CGSize(width: 880, height: 560))
        #expect(window.model.shortName(of: selection) == short)
        // At least as wide as its words are at the smallest size they are written in.
        let words = NSAttributedString(string: short, attributes: [.font: NSFont.preferredFont(forTextStyle: .caption1)]).size().width
        #expect(try place(of: "Selected: \(window.model.spokenName(of: selection))", in: window).width >= words.rounded(.down))
        state.selection = Selection(reference: selection.reference, face: nil)
        #expect(window.model.shortName(of: try #require(state.selection)) == short + ", gone")
    }

    @Test func partIsDrawnUnderTheToolbarAndThePanes() async {
        let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(sidebarShown: true))
        let part = window.controller.panes.partItem.viewController.view
        #expect(part.frame.size == CGSize(width: 1280, height: 800))
        #expect(part.safeAreaInsets.left >= WindowLayout.sidebarWidths.lowerBound)
        #expect(part.safeAreaInsets.top > 0)
    }

    @Test func layoutComesBackAsItWasLeft() async {
        let window = await TestWindow(DesignFixtures.tray())
        var saved: [WindowLayout] = []
        window.controller.onLayoutChange = { saved.append($0) }
        let panes = window.controller.panes
        panes.splitView.setPosition(1280 - 430, ofDividerAt: 1)
        await window.settle()
        window.model.perform(.toggleSidebar)
        await window.settle()
        #expect(!panes.sidebarItem.isCollapsed)
        #expect(saved.last?.inspectorWidth == 430)
        #expect(saved.last?.sidebarShown == true)

        window.model.perform(.toggleInspector)
        await window.settle()
        #expect(panes.inspectorItem.isCollapsed)
        #expect(saved.last == WindowLayout(sidebarShown: true, inspectorShown: false, inspectorWidth: 430))
        window.model.perform(.toggleInspector)
        await window.settle()
        #expect(width(panes.inspectorItem) == 430)

        let reopened = await TestWindow(DesignFixtures.tray(), layout: saved.last!)
        #expect(!reopened.controller.panes.sidebarItem.isCollapsed)
        #expect(width(reopened.controller.panes.inspectorItem) == 430)
    }

    @Test func theSecondIterationOpensTheSidebarOnce() async {
        let state = DesignFixtures.tray()
        let all = state.iterations
        state.iterations = [all[0]]
        let window = await TestWindow(state)
        var saved: [WindowLayout] = []
        window.controller.onLayoutChange = { saved.append($0) }
        let sidebar = window.controller.panes.sidebarItem
        #expect(sidebar.isCollapsed)
        state.iterations = Array(all.prefix(2))
        await window.settle()
        #expect(!sidebar.isCollapsed)
        #expect(saved.last?.sidebarShown == true)

        window.model.perform(.toggleSidebar)
        await window.settle()
        state.iterations = all
        await window.settle()
        #expect(sidebar.isCollapsed, "what the user closed stays closed")
    }

    @Test func openingAWindowDoesNotReportAChange() async {
        let window = await TestWindow(DesignFixtures.tray())
        var changes = 0
        window.controller.onLayoutChange = { _ in changes += 1 }
        window.window.setContentSize(CGSize(width: 1000, height: 700))
        await window.settle()
        #expect(changes == 0)
        #expect(window.model.layout == WindowLayout())
    }

    @Test func conversationOpensAtItsEndAndFollowsIt() async throws {
        let window = await TestWindow(DesignFixtures.trayTurnRunning(), size: CGSize(width: 880, height: 560))
        let scroll = try #require(window.views(NSScrollView.self, in: window.controller.panes.inspectorItem.viewController.view).first)
        func distanceFromEnd() -> Double { scroll.documentView!.bounds.height - scroll.documentVisibleRect.maxY }
        #expect(scroll.documentView!.bounds.height > scroll.documentVisibleRect.height)
        #expect(abs(distanceFromEnd()) < 1)
        window.state.transcript.append(TranscriptItem(.assistant(text: String(repeating: "More words. ", count: 60))))
        await window.settle()
        #expect(abs(distanceFromEnd()) < 1)
    }

    @Test func layoutSurvivesStorage() throws {
        let layout = WindowLayout(sidebarShown: true, inspectorShown: false, inspectorWidth: 412, segment: .design)
        #expect(try JSONDecoder().decode(WindowLayout.self, from: JSONEncoder().encode(layout)) == layout)
    }
}
