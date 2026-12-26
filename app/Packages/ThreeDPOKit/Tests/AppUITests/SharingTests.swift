import AppKit
@testable import AppUI
import Core
import SwiftUI
import TestSupport
import Testing
import Viewport

/// Makes files of nothing and remembers which were asked for.
@MainActor
final class FakeDesignFiles: DesignFiles {
    private(set) var made: [DesignFile] = []
    var error: (any Error)?

    func makeFile(_ file: DesignFile) throws -> URL {
        if let error { throw error }
        made.append(file)
        return URL(filePath: "/none/Design.\(file.fileExtension)")
    }

    private(set) var beds: [Int] = []
    func makePrintFile(ofBed bed: Int) throws -> URL {
        beds.append(bed)
        return URL(filePath: "/none/Design bed \(bed).gcode.3mf")
    }
}

/// Files leaving the window. No share menu and no alert is put on screen, and nothing is dragged.
@MainActor @Suite(.serialized) struct SharingTests {
    /// A window's way out, with the share menu and the questions caught.
    @MainActor private final class Desk {
        let files = FakeDesignFiles()
        let sharing: FileSharing
        var presented: [URL] = []
        var asked: [NSAlert] = []
        var saved: [URL] = []

        init(_ state: DesignState, answer: NSApplication.ModalResponse = .alertFirstButtonReturn) {
            sharing = FileSharing(state: state, files: files)
            sharing.present = { [unowned self] file, _ in presented.append(file) }
            sharing.chooseWhereToSave = { [unowned self] file, _ in saved.append(file) }
            sharing.ask = { [unowned self] alert, reply in
                asked.append(alert)
                reply(answer)
            }
        }

        func share(_ file: DesignFile) async {
            sharing.share(file)
            // The share menu follows a turn later.
            for _ in 0..<5 { await Task.yield() }
        }
    }

    private static func ready(_ state: DesignState) -> DesignState {
        state.printFile = PrintFile(file: URL(filePath: "/none/part.gcode.3mf"), name: state.title, summary: state.sliceSummary!)
        return state
    }

    // MARK: what there is to take

    @Test func onlyFilesOfThePartOnScreenAreOffered() {
        func offered(_ change: (DesignState) -> Void) -> [DesignFile] {
            let state = Self.ready(DesignFixtures.tray())
            change(state)
            return DesignFile.allCases.filter(state.offers)
        }
        let designs: [DesignFile] = [.design, .designWithoutHistory]
        #expect(offered { _ in } == DesignFile.allCases)
        #expect(offered { $0.printFile = nil } == designs + [.model, .cadModel])
        #expect(offered { $0.previewing = $0.iterations[0].id } == designs)
        #expect(offered { $0.isTurnRunning = true } == designs + [.printFile])
        #expect(offered { $0.pendingValues = ["WALL": .number(3)] } == designs + [.printFile])
        #expect(offered { $0.buildError = "no solid" } == designs + [.printFile])
        #expect(!DesignFixtures.importedMesh().offers(.cadModel), "an imported mesh has no CAD model")
        #expect(DesignFile.allCases.allSatisfy { !DesignFixtures.empty().offers($0) })
    }

    // MARK: the Share menu

    @Test func theUsersOwnDesignIsSharedWithoutAQuestion() async {
        for file in DesignFile.allCases {
            let desk = Desk(Self.ready(DesignFixtures.tray()))
            await desk.share(file)
            #expect(desk.files.made == [file] && desk.presented.count == 1 && desk.asked.isEmpty)
        }
    }

    @Test(arguments: [DesignFile.design, .designWithoutHistory, .model, .printFile])
    func someoneElsesModelIsSharedOnlyIfTheUserSaysSo(file: DesignFile) async {
        let refused = Desk(Self.ready(DesignFixtures.importedMesh()))
        await refused.share(file)
        #expect(refused.asked.map { $0.buttons.map(\.title) } == [["Cancel", "Share Anyway"]])
        #expect(refused.files.made.isEmpty && refused.presented.isEmpty, "no file is even made")

        let agreed = Desk(Self.ready(DesignFixtures.importedMesh()), answer: .alertSecondButtonReturn)
        await agreed.share(file)
        #expect(agreed.files.made == [file] && agreed.presented.count == 1)
    }

    @Test func aFileThatCannotBeMadeIsSaid() async {
        let desk = Desk(DesignFixtures.tray())
        desk.files.error = CocoaError(.fileWriteOutOfSpace)
        await desk.share(.model)
        #expect(desk.presented.isEmpty && desk.asked.count == 1)
    }

    @Test func theMenuHasEveryFileAndFollowsTheState() async throws {
        #expect(Command.sharing.compactMap(\.sharedFile) == DesignFile.allCases)
        let window = await TestWindow(DesignFixtures.importedMesh())
        let items = try #require(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "Share")?.submenu?.items)
        #expect(items.map(\.title) == ["Design…", "Design Without History…", "3D Model (STL)…", "CAD Model (STEP)…", "Print File…"])
        #expect(items.map(window.controller.validateMenuItem) == [true, true, true, false, false])
        var presented: [URL] = []
        window.model.sharing.ask = { _, reply in reply(.alertSecondButtonReturn) }
        window.model.sharing.present = { file, _ in presented.append(file) }
        window.controller.performDesignCommand(items[2])
        await window.settle()
        #expect(window.files.made == [.model] && presented.map(\.lastPathComponent) == ["Design.stl"])
    }

    // MARK: saving a copy, without a drag

    @Test func aFileIsSavedWithTheSameQuestionAsAnExport() async throws {
        let own = Desk(Self.ready(DesignFixtures.tray()))
        for file in [DesignFile.model, .cadModel, .printFile] { own.sharing.save(file) }
        for _ in 0..<5 { await Task.yield() }
        #expect(own.saved.map(\.lastPathComponent) == ["Design.stl", "Design.step", "Design.gcode.3mf"] && own.asked.isEmpty)

        let refused = Desk(DesignFixtures.importedMesh())
        refused.sharing.save(.model)
        for _ in 0..<5 { await Task.yield() }
        #expect(refused.asked.map { $0.buttons[1].title } == ["Export Anyway"])
        #expect(refused.files.made.isEmpty && refused.saved.isEmpty)
    }

    @Test func aSavedFileIsACopyWhereTheUserSaid() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = folder.appending(component: "made.stl"), place = folder.appending(component: "saved.stl")
        try Data("solid".utf8).write(to: made)
        final class Files: DesignFiles {
            let file: URL
            init(_ file: URL) { self.file = file }
            func makeFile(_ kind: DesignFile) throws -> URL { file }
            func makePrintFile(ofBed bed: Int) throws -> URL { file }
        }
        let files = Files(made), sharing = FileSharing(state: DesignFixtures.tray(), files: files)
        sharing.chooseWhereToSave = { _, save in save(place) }
        sharing.save(.model)
        for _ in 0..<5 { await Task.yield() }
        #expect(try Data(contentsOf: place) == Data("solid".utf8))
    }

    // MARK: dragging

    @Test func theUsersOwnFilesCanBeDraggedAtOnce() {
        let desk = Desk(Self.ready(DesignFixtures.tray()))
        #expect(desk.sharing.fileToDrag(.model)?.lastPathComponent == "Design.stl")
        #expect(desk.sharing.fileToDrag(.printFile)?.lastPathComponent == "Design.gcode.3mf")
        #expect(desk.asked.isEmpty)
    }

    @Test func someoneElsesModelIsDraggedOnlyAfterTheUserHasAgreed() {
        let refused = Desk(DesignFixtures.importedMesh())
        #expect(refused.sharing.fileToDrag(.model) == nil && refused.sharing.fileToDrag(.model) == nil)
        #expect(refused.asked.map { $0.buttons[1].title } == ["Allow Dragging Anyway", "Allow Dragging Anyway"])
        #expect(refused.files.made.isEmpty)

        let state = DesignFixtures.importedMesh()
        let agreed = Desk(state, answer: .alertSecondButtonReturn)
        #expect(agreed.sharing.fileToDrag(.model) == nil, "the drag it was asked in place of is over")
        #expect(agreed.sharing.fileToDrag(.model) != nil && agreed.asked.count == 1)
        state.source?.title = "Another model"
        #expect(agreed.sharing.fileToDrag(.model) == nil && agreed.asked.count == 2)
    }

    @Test func aDragGivesACopyAndOnlyToOtherApps() throws {
        #expect(FileDragHandle.Handle.operations(.outsideApplication) == .copy)
        #expect(FileDragHandle.Handle.operations(.withinApplication) == [])
        let handle = FileDragHandle.Handle(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
        #expect(handle.draggingItem(at: .zero) == nil)
        handle.file = { URL(filePath: "/none/Design.stl") }
        let item = try #require(handle.draggingItem(at: .zero)?.item as? NSURL)
        #expect(item.isFileURL && item.lastPathComponent == "Design.stl")
    }

    @Test func eachFileInTheInspectorCanBeDraggedOrShared() async throws {
        let window = await TestWindow(Self.ready(DesignFixtures.tray()), layout: WindowLayout(segment: .design, openSections: ["files": true]))
        await window.scrollInspectorToEnd()
        #expect(window.views(FileDragHandle.Handle.self).map(\.fileExtension) == ["stl", "step", "gcode.3mf"])
        var presented: [URL] = []
        window.model.sharing.present = { file, _ in presented.append(file) }
        try await window.press("Share CAD Model (STEP)")
        #expect(presented.map(\.lastPathComponent) == ["Design.step"])
        var saved: [URL] = []
        window.model.sharing.chooseWhereToSave = { file, _ in saved.append(file) }
        try await window.press("Save Print File")
        #expect(saved.map(\.lastPathComponent) == ["Design.gcode.3mf"])
        let names = window.accessibleElements().map(\.name)
        #expect(names.contains { $0.hasPrefix("3D Model (STL)") && $0.contains("For any slicer") })
        // A press on a row reaches the handle and not the form under it.
        let handle = window.views(FileDragHandle.Handle.self)[0]
        let middle = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        let frame = try #require(window.window.contentView?.superview)
        #expect(frame.hitTest(frame.convert(middle, from: nil)) === handle)
    }

    // MARK: the space-bar preview

    @Test func thePreviewSaysThePrintAndTheChecksInTheUsersUnits() {
        var iteration = DesignFixtures.tray().iterations[2]
        #expect(DesignPreview.facts(iteration, .imperial) == ["49 min · 36.2 g · 39.1 ft", "Checks passed"])
        #expect(DesignPreview.facts(iteration, .metric).first == "49 min · 36.2 g · 11.93 m")
        iteration.metrics?.slice = nil
        iteration.metrics?.checks = [Check(name: "size", status: .fail, detail: ""), Check(name: "volume", status: .ok, detail: "")]
        #expect(DesignPreview.facts(iteration, .imperial) == ["1 check failed"])
        iteration.metrics = nil
        #expect(DesignPreview.facts(iteration, .imperial) == ["The part does not build"])
        #expect(DesignPreview.facts(nil, .imperial).isEmpty)
    }

    @Test func thePreviewOfAPartInSeveralColoursSaysWhatTheyCost() {
        #expect(DesignPreview.facts(DesignFixtures.nameTag().iterations[0], .metric) == ["25 min · 7.4 g · 2.45 m", "3 colors · 6 color changes · 3.9 g purged", "Checks passed"])
    }

    @Test func thePreviewIsReadInWords() async {
        let iteration = DesignFixtures.tray().iterations[2]
        let window = await TestWindow(DesignFixtures.tray())
        window.window.contentViewController = nil
        window.window.contentView = NSHostingView(rootView: DesignPreview(picture: nil, iteration: iteration, units: .imperial))
        await window.settle()
        let names = window.accessibleElements().map(\.name)
        #expect(names.contains("Overall size: 3.94 by 2.36 by 0.98 inches") && names.contains("Checks passed") && !names.contains { $0.contains("×") })
    }

    @Test(arguments: [false, true])
    func thePreviewMatchesItsReference(dark: Bool) async throws {
        try await expectPreview("documentPreview", of: DesignFixtures.tray(), dark: dark)
    }

    @Test(arguments: [false, true])
    func thePreviewInColourMatchesItsReference(dark: Bool) async throws {
        try await expectPreview("documentPreviewColors", of: DesignFixtures.nameTag(), dark: dark)
    }

    private func expectPreview(_ name: String, of state: DesignState, dark: Bool) async throws {
        let iteration = state.iterations.last
        let mesh = try #require(state.mesh)
        func picture(_ appearance: ViewportAppearance) throws -> Data? {
            try NSBitmapImageRep(cgImage: ViewportImage.render(mesh, width: 512, height: 512, appearance: appearance)).representation(using: .png, properties: [:])
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DesignPreview(picture: try picture(.light), darkPicture: try picture(.dark), iteration: iteration, units: .imperial))
        window.setContentSize(NSSize(width: 560, height: 640))
        let panel = await TestPanel(NSWindowController(window: window), dark: dark)
        try await expectReference("\(name)-\(dark ? "dark" : "light")", settle: panel.settle, picture: panel.picture)
    }
}
