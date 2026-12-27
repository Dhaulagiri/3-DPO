import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing

/// Nothing in the Design segment or the list of iterations moves while a change is built and sliced.
@MainActor @Suite(.serialized) struct SteadyTests {
    /// Tall enough to have every section on screen.
    private func window(_ state: DesignState) async -> TestWindow {
        let window = await TestWindow(state, layout: WindowLayout(sidebarShown: true, segment: .design, openSections: ["files": true]), size: CGSize(width: 1280, height: 2600))
        window.model.setup = SetupFixtures.setup()
        await window.settle()
        return window
    }

    /// How far down each section, some of the rows between them and each iteration is.
    private func places(_ window: TestWindow) -> [String: CGFloat] {
        let names = ["Print", "Copies", "Print Quality", "Supports", "Pieces", "Pegs", "Parameters: Outside", "Walls", "Label", "Checks", "Files", "Save CAD Model (STEP)"]
        var places: [String: CGFloat] = [:]
        for element in window.accessibleElements() where names.contains(element.name) && places[element.name] == nil {
            places[element.name] = element.frame.midY
        }
        if let list = window.views(NSOutlineView.self).first {
            for row in 0..<list.numberOfRows { places["Row \(row)"] = list.rect(ofRow: row).minY }
        }
        return places
    }

    private func expectSteady(_ window: TestWindow, _ before: [String: CGFloat], _ step: String) async {
        await window.settle()
        let now = places(window)
        for (name, place) in before { #expect(now[name].map { abs($0 - place) < 1 } == true, "\(name) moved from \(place) to \(now[name] ?? -1), \(step)") }
    }

    @Test(arguments: [false, true]) func theDesignSegmentStaysStillWhileAChangeIsSliced(inTwoColours: Bool) async throws {
        let (state, folder) = try SetupFixtures.printReady()
        defer { try? FileManager.default.removeItem(at: folder) }
        if inTwoColours { SetupFixtures.twoColours(state) }
        let window = await window(state), file = state.printFile
        let before = places(window)
        #expect(["Print Quality", "Parameters: Outside", "Checks", "Save CAD Model (STEP)", "Row 2"].allSatisfy { before[$0] != nil })
        #expect(Controls.words(in: window.window).contains("Print file ready"))

        (state.printFile, state.sliceIsCurrent) = (nil, false)
        state.pendingValues = ["DIVIDERS": .number(3)]
        for phase in [Activity.Phase.rebuilding, .idle, .building, .slicing] {
            state.activity = Activity(phase, "Working…")
            if phase == .building { state.pendingValues = [:] }
            await expectSteady(window, before, "while \(phase)")
        }
        let words = Controls.words(in: window.window)
        #expect(words.contains("Print file not ready yet") && words.contains("The figures above are from before the last change."))
        #expect(!words.contains("Nothing prints until you press Send there."))
        window.model.sendToBambuConnect()
        #expect(window.model.handOff == nil, "there is nothing to send")

        (state.printFile, state.sliceIsCurrent, state.activity) = (file, true, Activity(.idle, "Sliced"))
        await expectSteady(window, before, "once sliced")
    }

    @Test func thePiecesStayWhileTheyAreMadeAgain() async {
        let state = SplitViewTests.shelf()
        let window = await window(state), layout = state.splitLayout, prints = state.bedPrints
        let before = places(window)
        #expect(["Pieces", "Pegs", "Supports", "Parameters: Outside", "Checks", "Files"].allSatisfy { before[$0] != nil })

        (state.splitLayout, state.bedPrints, state.sliceIsCurrent) = (nil, [], false)
        for phase in [Activity.Phase.rebuilding, .idle, .building] {
            state.activity = Activity(phase, "Working…")
            state.isSplitting = phase == .building
            await expectSteady(window, before, "while \(phase)")
        }
        #expect(window.model.print(ofBed: 1) == nil && window.model.shownBed == nil)
        (state.splitLayout, state.isSplitting, state.activity) = (layout, false, Activity(.slicing, "Slicing bed 1 of 2…"))
        await expectSteady(window, before, "with the new pieces")
        state.bedPrints = [prints[0]]
        await expectSteady(window, before, "with one bed sliced")
        (state.bedPrints, state.sliceIsCurrent, state.activity) = (prints, true, Activity(.idle, "Sliced"))
        await expectSteady(window, before, "once sliced")
    }

    @Test func anIterationKeepsItsHeightWhenItsFiguresArrive() async throws {
        let state = DesignFixtures.tray()
        let head = try #require(state.iterations.firstIndex { $0.id == state.head }), sliced = state.iterations[head].metrics?.slice
        #expect(sliced != nil && state.iterations[head].parent != nil)
        state.iterations[head].metrics?.slice = nil
        (state.sliceIsCurrent, state.activity) = (false, Activity(.slicing, "Slicing for the printer…"))
        let window = await window(state)
        let before = places(window).filter { $0.key.hasPrefix("Row") }
        #expect(before.count > 2)
        state.iterations[head].metrics?.slice = sliced
        (state.sliceIsCurrent, state.activity) = (true, Activity(.idle, "Sliced"))
        await expectSteady(window, before, "once sliced")
    }

    /// What will not be sliced does not say that a print file is on its way.
    @Test func nothingIsAwaitedThatWillNotCome() {
        let state = DesignFixtures.tray()
        let model = WindowModel(state: state, actions: RecordingDesignActions(), layout: WindowLayout())
        (state.sliceIsCurrent, state.activity) = (false, Activity(.slicing, "Slicing for the printer…"))
        #expect(model.awaitsSlice)
        state.activity = Activity(.failed, "Slicing failed")
        #expect(!model.awaitsSlice)
        state.activity = Activity(.waitingForUser, "Choose how to print this project")
        #expect(!model.awaitsSlice)
        state.activity = Activity(.building, "Building…")
        state.buildError = "no part"
        #expect(!model.awaitsSlice)
        state.buildError = nil
        state.previewing = state.iterations.first?.id
        #expect(!model.awaitsSlice)
    }
}
