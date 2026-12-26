import Core
import DesignDocument
import Foundation
@testable import Session
import TestSupport
import Testing

/// Other saved designs printed on the same bed: each is a copy kept in this document, in its own
/// colours, and the design that is open stays the only one that is edited.
@MainActor @Suite struct PrintWithTests {
    private static let p2s = PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic")

    private static func bench(_ code: String = Script.block(), colour: String? = nil, title: String = "Tray") async throws -> Bench {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.write(code), Script.build, Script.ended()]])])
        var printer = p2s
        printer.colour = colour
        bench.session.setPrinter(printer)
        bench.session.setTitle(title)
        try await bench.turn("A block")
        return bench
    }

    /// A tray that is open, and a blue lid saved beside it.
    private static func trayAndLid(lid code: String = Script.block(30, 30, 2)) async throws -> (tray: Bench, lid: Bench, file: URL) {
        let tray = try await bench(), lid = try await bench(code, colour: "#2F5FD0", title: "Lid")
        let file = try await lid.saved(as: "Lid")
        tray.known.files[lid.session.record.workingFolder] = file
        return (tray, lid, file)
    }

    private static func add(_ file: URL, to bench: Bench) async throws -> AddedDesign {
        bench.session.printWith(file)
        try await bench.settle()
        return try #require(bench.state.added.last, "\(bench.state.addProblem ?? "not added")")
    }

    @Test func anotherDesignIsShownSlicedSavedAndUndoneAsOneStep() async throws {
        let (tray, _, file) = try await Self.trayAndLid()
        let alone = try #require(tray.state.sliceSummary), code = tray.codeInWorkingFolder

        tray.session.printWith(file)
        #expect(tray.state.adding == "Lid")
        try await tray.settle()
        let lid = try #require(tray.state.added.first)
        #expect(tray.state.added.count == 1 && tray.state.adding == nil && tray.state.addProblem == nil)
        #expect(lid.name == "Lid" && lid.count == 1 && lid.size == [30, 30, 2])
        #expect(lid.filaments == [ProjectFilament(slot: 1, name: "Bambu PLA Basic", colour: "#2F5FD0")], "its own colour")
        // Beside the tray, where the layout says, in its colour.
        #expect(tray.state.shownOthers.map(\.offsets) == [[[41, 0]]] && tray.state.shownOthers.first?.colours == ["#2F5FD0"])
        #expect(tray.state.shownOthers.first?.mesh.boundsMax.x == 15)

        let request = try #require(await tray.engine.sliceRequests.last)
        #expect(request.copies == 1 && request.title == "Tray" && request.others.map(\.copies) == [1])
        #expect(!request.others[0].folder.path.hasPrefix(tray.workingFolder.path + "/"), "where an agent cannot write")
        let summary = try #require(tray.state.sliceSummary)
        #expect(tray.state.sliceIsCurrent && summary.others == [PrintedOther(name: "Lid", copies: 1, id: lid.id)])
        #expect(summary.grams > alone.grams, "time and filament are for everything")
        #expect(summary.filaments.map(\.colour) == [nil, "#2F5FD0"])
        #expect(tray.state.activity.line(in: .imperial).contains("· with Lid"))
        #expect(tray.state.printFile?.summary.others?.first?.name == "Lid")
        #expect(tray.head?.metrics?.slice?.others?.first?.id == lid.id)
        #expect(tray.iterations.count == 1 && tray.codeInWorkingFolder == code, "the design itself is as it was")
        let note = try #require(tray.session.record.notesForAgent.last)
        #expect(note.contains("Lid (30 x 30 x 2 mm each)") && note.contains("you cannot change them"))

        #expect(tray.undo.undoActionName == "Add to Print")
        try await tray.undoOnce()
        #expect(tray.state.added.isEmpty && tray.state.shownOthers.isEmpty && tray.state.sliceSummary == alone && tray.state.sliceIsCurrent)
        #expect(tray.session.record.notesForAgent.last?.contains("nothing else now") == true)
        try await tray.redoOnce()
        #expect(tray.state.added == [lid] && tray.state.sliceSummary?.others?.first?.id == lid.id)
    }

    @Test func aCountAndARemovalAreEachOneStepAndASeriesIsSlicedOnce() async throws {
        let (tray, _, file) = try await Self.trayAndLid()
        let lid = try await Self.add(file, to: tray)
        let slices = await tray.engine.sliceRequests.count

        for count in 2...4 { tray.session.setCount(count, ofAdded: lid.id) }
        try await tray.settle()
        #expect(tray.state.added.first?.count == 4 && tray.state.objectsOnBed == 5)
        #expect(tray.state.shownOthers.first?.offsets == [[41, 0], [77, 0], [113, 0], [149, 0]])
        #expect(await tray.engine.sliceRequests.count == slices + 1)
        #expect(await tray.engine.sliceRequests.last?.others.first?.copies == 4)
        #expect(tray.state.activity.line(in: .imperial).contains("· with 4 of Lid"))
        #expect(tray.undo.undoActionName == "Change Count")
        try await tray.undoOnce()
        #expect(tray.state.added.first?.count == 3)

        tray.session.setCopies(2)
        try await tray.settle()
        #expect(tray.state.shownCopies == [[-46, 0]] && tray.state.sliceSummary?.copies == 2 && tray.state.sliceSummary?.others?.first?.copies == 3)

        tray.session.removeFromPrint(lid.id)
        try await tray.settle()
        #expect(tray.state.added.isEmpty && tray.state.sliceSummary?.others == nil && tray.state.sliceIsCurrent)
        #expect(await tray.engine.sliceRequests.last == SliceRequest(copies: 2))
        #expect(tray.undo.undoActionName == "Remove from Print")
        try await tray.undoOnce()
        #expect(tray.state.added.first?.count == 3 && tray.state.shownOthers.first?.offsets.count == 3, "what was kept of it is still there")
        #expect(tray.state.sliceIsCurrent)
    }

    @Test func whatIsAddedIsKeptInTheDocumentAndPrintsWithoutTheOther() async throws {
        let (tray, lidBench, file) = try await Self.trayAndLid(lid: Script.block(30, 30, 2, extra: FakeEngine.coloursMarker))
        lidBench.package.setSourceAttribution(SourceAttribution(title: "Snap lid", designer: "A. Maker", licence: "CC BY 4.0", project: ProjectInfo(plates: [], filaments: [])))
        _ = try await lidBench.saved(as: "Lid")
        let lid = try await Self.add(file, to: tray)
        #expect(lid.bodies.map(\.label) == ["block", "lid"] && lid.bodies.map(\.colour) == ["#FFFFFF", "#FF0000"])
        #expect(lid.source?.designer == "A. Maker" && lid.source?.licence == "CC BY 4.0" && lid.source?.project == nil, "the credit goes with it")
        #expect(tray.state.shownOthers.first?.colours == ["#FFFFFF", "#FF0000"])
        #expect(Set(tray.package.files(ofAdded: lid.id).keys) == ["piece.json", "view.pkvm", "body-1.stl", "body-2.stl"])
        let sliced = try #require(await tray.engine.sliceRequests.last?.others.first?.folder)
        #expect(FileManager.default.fileExists(atPath: sliced.appending(path: "bodies/2.stl").path))

        // The other document is gone, and this one is closed and opened again.
        try FileManager.default.removeItem(at: file)
        let again = try await tray.reopened()
        try await again.settle()
        #expect(again.state.added == [lid] && again.state.shownOthers.first?.offsets == [[41, 0]])
        #expect(again.state.changedOriginals.isEmpty && again.package.transcript.count == tray.package.transcript.count)
        again.session.setCount(2, ofAdded: lid.id)
        try await again.settle()
        #expect(again.state.sliceSummary?.others == [PrintedOther(name: "Lid", copies: 2, id: lid.id)] && again.state.sliceIsCurrent)

        // Shared without its history, it still has what it prints with and nothing of the lid's conversation.
        let shared = try DesignPackage(fileWrapper: FileWrapper(serializedRepresentation: try #require(again.package.fileWrapperWithoutHistory().serializedRepresentation))!)
        #expect(shared.added.map(\.name) == ["Lid"] && shared.files(ofAdded: lid.id).count == 4 && shared.transcript.isEmpty)
    }

    @Test func whatDoesNotFitIsSaidAndNothingIsSliced() async throws {
        let (tray, _, file) = try await Self.trayAndLid()
        let lid = try await Self.add(file, to: tray)
        await tray.engine.setCopiesThatFit(3)
        let slices = await tray.engine.sliceRequests.count
        tray.session.setCount(5, ofAdded: lid.id)
        try await tray.settle()
        #expect(tray.state.bedProblem == "“Lid” does not fit on the bed with the rest.")
        #expect(tray.state.activity == Activity(.failed, "“Lid” does not fit on the bed with the rest"))
        #expect(tray.state.shownOthers.first?.offsets.count == 2, "only what fits is shown")
        #expect(tray.state.printFile == nil && !tray.state.sliceIsCurrent && !tray.state.canAddCopy)
        #expect(await tray.engine.sliceRequests.count == slices, "never some of them in place of all")

        tray.session.setCount(2, ofAdded: lid.id)
        try await tray.settle()
        #expect(tray.state.bedProblem == nil && tray.state.sliceIsCurrent && tray.state.printFile != nil)

        // Filaments that cannot be loaded together are a reason of the same kind.
        await tray.engine.setBedProblem("Together, what is on the bed needs 5 filaments, and the printer changes between 4.")
        tray.session.setCopies(2)
        try await tray.settle()
        #expect(tray.state.bedProblem?.contains("5 filaments") == true && tray.state.printFile == nil)
    }

    @Test func aDesignThatCannotBePrintedIsNotAddedAndTheReasonIsSaid() async throws {
        let tray = try await Self.bench()
        let step = tray.undo.undoActionName
        func refused(_ file: URL) async throws -> String {
            tray.session.printWith(file)
            try await tray.settle()
            #expect(tray.state.added.isEmpty && tray.undo.undoActionName == step && tray.state.adding == nil)
            return try #require(tray.state.addProblem)
        }
        let broken = try await Self.bench(Script.block(extra: "# " + FakeEngine.buildErrorMarker), title: "Broken")
        #expect(try await refused(broken.saved(as: "Broken")).contains("“Broken” does not build as it is saved"))
        let unchecked = try await Self.bench(Script.block(extra: "# " + FakeEngine.checkFailMarker), title: "Big")
        #expect(try await refused(unchecked.saved(as: "Big")).hasPrefix("“Big” cannot be printed on this printer as it is: the size"))
        let empty = try Bench()
        #expect(try await refused(empty.saved(as: "Empty")) == "“Empty” has no object yet, so there is nothing of it to print.")
        #expect(try await refused(tray.saved(as: "Tray")) == "This is the design you are adding to. To print more of it, use Copies.")
        #expect(try await refused(tray.folder.appending(component: "Nothing.3dpo")).hasPrefix("“Nothing” could not be opened"))
        #expect(tray.state.sliceIsCurrent, "the print is as it was")
    }

    @Test func aProjectPrintedAsItsDesignerSetItUpIsNotCombinedEitherWay() async throws {
        func project(_ title: String) async throws -> Bench {
            let bench = try Bench()
            bench.session.setTitle(title)
            try await bench.settle()
            await bench.engine.setImport(project: ProjectInfo(plates: [ProjectPlate(index: 1, objects: 1)], filaments: [ProjectFilament(slot: 1, name: "Bambu PLA Basic", colour: "#FFFFFF")], layerCommands: 0))
            let file = bench.folder.appending(component: "box.3mf")
            try Data("a project".utf8).write(to: file)
            bench.session.importModel(from: file)
            try await bench.settle()
            #expect(bench.state.projectPrint?.choice == .designers)
            return bench
        }
        // Onto a project that is printed with its designer's settings, nothing is added.
        let (_, _, lid) = try await Self.trayAndLid()
        let host = try await project("Knob")
        host.session.printWith(lid)
        try await host.settle()
        #expect(host.state.added.isEmpty && host.state.addProblem?.contains("choose 3-DPO’s settings first") == true)
        host.session.chooseProjectSettings(.apps)
        try await host.settle()
        _ = try await Self.add(lid, to: host)
        host.session.chooseProjectSettings(.designers)
        #expect(host.state.projectPrint?.choice == .apps, "not while it shares the bed")

        // And such a project is not added to another design's print.
        let tray = try await Self.bench(), other = try await project("Knob")
        tray.session.printWith(try await other.saved(as: "Knob"))
        try await tray.settle()
        #expect(tray.state.added.isEmpty && tray.state.addProblem?.hasPrefix("“Knob” is printed as its designer set it up") == true)
        other.session.chooseProjectSettings(.apps)
        _ = try await Self.add(other.saved(as: "Knob"), to: tray)
    }

    @Test func aChangedOriginalIsSaidAndTakenOnlyWhenAsked() async throws {
        let (tray, lidBench, file) = try await Self.trayAndLid()
        let lid = try await Self.add(file, to: tray)
        tray.session.setCount(2, ofAdded: lid.id)
        try await tray.settle()
        let taken = try #require(tray.state.added.first)
        #expect(tray.state.changedOriginals.isEmpty)

        try await lidBench.set("LENGTH", to: 50)
        _ = try await lidBench.saved(as: "Lid")
        tray.session.lookForChangedOriginals()
        #expect(tray.state.changedOriginals == [lid.id] && tray.state.added == [taken], "said, and not swapped")
        try await tray.settle()
        #expect(tray.state.sliceSummary?.others?.first?.id == lid.id)

        tray.session.updateAdded(lid.id)
        try await tray.settle()
        let newer = try #require(tray.state.added.first)
        #expect(tray.state.added.count == 1 && newer.id != lid.id && newer.size == [50, 30, 2] && newer.count == 2 && newer.name == "Lid")
        #expect(tray.state.changedOriginals.isEmpty && tray.state.sliceSummary?.others?.first?.id == newer.id && tray.state.sliceIsCurrent)
        #expect(tray.undo.undoActionName == "Update Added Design")
        try await tray.undoOnce()
        #expect(tray.state.added == [taken] && tray.state.changedOriginals == [lid.id])

        // A design that cannot be found is left as it is.
        tray.known.files = [:]
        tray.session.lookForChangedOriginals()
        #expect(tray.state.changedOriginals.isEmpty)
    }

    @Test func theAgentIsToldWhatElseIsOnTheBedAndWhyNothingWasSliced() async throws {
        let (tray, _, file) = try await Self.trayAndLid()
        let lid = try await Self.add(file, to: tray)
        await tray.engine.setCopiesThatFit(1)
        tray.session.setCount(2, ofAdded: lid.id)
        try await tray.settle()
        let result = await tray.session.buildForAgent(slicing: true)
        #expect(result.isError && result.text.contains("not sliced: “Lid” does not fit on the bed with the rest. The user chose in the app what is printed together"))
        #expect(tray.session.record.notesForAgent.filter { $0.hasPrefix("Printed on the same bed") }.count == 1)
    }
}
