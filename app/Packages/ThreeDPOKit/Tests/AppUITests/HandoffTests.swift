import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing

/// The print file and Bambu Connect. Every link goes to `FakeLinkOpener`, which opens nothing.
///
/// The hand-off's place in the window reads the app's one `AppSetup`, so these tests run one at a
/// time and put it back. No other test's design has a print file, so no other test reads it.
@MainActor @Suite(.serialized) struct HandoffTests {
    private func withShared<Result>(_ setup: AppSetup, _ body: () async throws -> Result) async rethrows -> Result {
        let shared = AppSetup.shared
        let before = (shared.report, shared.links, shared.linksAreRecorded, shared.usesTools)
        (shared.report, shared.links, shared.linksAreRecorded) = (setup.report, setup.links, setup.linksAreRecorded)
        // What is missing here must not reach the part area of a window in another test.
        shared.usesTools = false
        defer { (shared.report, shared.links, shared.linksAreRecorded, shared.usesTools) = before }
        return try await body()
    }

    // MARK: the link

    nonisolated static let repository: URL = {
        var folder = URL(filePath: #filePath)
        for _ in 0..<6 { folder.deleteLastPathComponent() }
        return folder
    }()
    nonisolated static let python = repository.appending(path: ".venv/bin/python")

    /// What the toolkit builds for the same file and name. This calls the function that writes
    /// the link and nothing that opens one.
    private func toolkitsLink(_ file: URL, _ name: String) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = Self.python
        process.arguments = ["-I", "-c", "import json, sys, pathlib; from threedpo.connect import import_url; path, name = json.load(sys.stdin.buffer); sys.stdout.write(import_url(pathlib.Path(path), name))"]
        // Not as arguments: Foundation takes the accents off the letters of those.
        let input = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        input.fileHandleForWriting.write(try JSONEncoder().encode([file.path(percentEncoded: false), name]))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self)
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: python.path), "needs the repository's Python environment (`uv sync`)"),
          arguments: ["Parts Tray", "tray", "Käse-Schütte № 5", "收纳盒", "50% & more? a/b #1 + ~x_y.z", "Crème \"brûlée\" 🍮"])
    func theLinkIsTheOneTheToolkitBuilds(name: String) throws {
        let folder = try Fixtures.temporaryFolder("link é \(name.replacing("/", with: "-"))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(component: "\(name.replacing("/", with: "-")).gcode.3mf")
        try Data().write(to: file)
        let link = try #require(BambuConnectLink.importing(file, named: name))
        let expected = try toolkitsLink(file, name)
        #expect(link.absoluteString == expected)
    }

    /// The path is spelled as the file system has it, with an accent as a character of its own.
    @Test func theLinkSaysTheFileAndTheName() throws {
        let link = try #require(BambuConnectLink.importing(URL(filePath: "/no such folder/Tray é.gcode.3mf"), named: "Tray & Lid"))
        #expect(link.absoluteString == "bambu-connect://import-file?path=%2Fno%20such%20folder%2FTray%20e%CC%81.gcode.3mf&name=Tray%20%26%20Lid&version=1.0.0")
    }

    // MARK: the button

    @Test func nothingIsOpenedUntilTheUserPressesTheButton() async throws {
        let (state, folder) = try SetupFixtures.printReady(named: "Käse Tray")
        defer { try? FileManager.default.removeItem(at: folder) }
        let links = FakeLinkOpener()
        try await withShared(SetupFixtures.setup(links: links)) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            await window.settle()
            #expect(Controls.words(in: window.window).contains("Nothing prints until you press Send there."))
            #expect(links.opened.isEmpty)

            #expect(Controls.press("Send to Bambu Connect", in: window.window))
            await window.settle()
            let link = try #require(BambuConnectLink.importing(state.printFile!.file, named: "Käse Tray"))
            #expect(links.opened == [link])
            #expect(Controls.words(in: window.window).contains("Bambu Connect was asked to open “Käse Tray”."))
        }
    }

    @Test func theCommandSendsTheFileOfThePartOnScreenOnly() async throws {
        let (state, folder) = try SetupFixtures.printReady(named: "Tray")
        defer { try? FileManager.default.removeItem(at: folder) }
        let links = FakeLinkOpener()
        try await withShared(SetupFixtures.setup(links: links)) {
            let window = await TestWindow(state)
            state.previewing = state.iterations.first?.id
            #expect(!window.model.isEnabled(.sendToBambuConnect), "an earlier iteration is on screen")
            state.previewing = nil
            #expect(window.model.isEnabled(.sendToBambuConnect))
            window.model.perform(.sendToBambuConnect)
            await window.settle()
            #expect(window.model.layout.segment == .design, "where what happened is said")
            let link = try #require(BambuConnectLink.importing(state.printFile!.file, named: "Tray"))
            #expect(links.opened == [link])
            #expect(Controls.words(in: window.window).contains("Bambu Connect was asked to open “Tray”."))
        }
    }

    @Test func withoutAFileThereIsNoButton() async throws {
        let links = FakeLinkOpener()
        await withShared(SetupFixtures.setup(links: links)) {
            let window = await TestWindow(DesignFixtures.tray(), layout: WindowLayout(segment: .design))
            #expect(!Controls.press("Send to Bambu Connect", in: window.window))
        }
        #expect(links.opened.isEmpty)
    }

    @Test func aRecordedLinkIsNeverSaidToHaveBeenSent() async throws {
        let (state, folder) = try SetupFixtures.printReady()
        defer { try? FileManager.default.removeItem(at: folder) }
        let links = FakeLinkOpener()
        try await withShared(SetupFixtures.setup(links: links, recorded: true)) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(Controls.words(in: window.window).contains("the link is only recorded"))
            #expect(Controls.press("Send to Bambu Connect", in: window.window))
            await window.settle()
            let words = Controls.words(in: window.window)
            #expect(words.contains("was recorded, not sent"))
            #expect(!words.contains("was asked to open"))
        }
        #expect(links.opened.count == 1)
    }

    @Test func aHandOffThatCannotHappenSaysWhy() throws {
        let (state, folder) = try SetupFixtures.printReady()
        let links = FakeLinkOpener()
        let setup = SetupFixtures.setup(links: links)
        links.succeeds = false
        #expect(setup.handOff(state.printFile!) == .notOpened)
        setup.linksAreRecorded = true
        #expect(setup.handOff(state.printFile!) == .notRecorded)
        setup.linksAreRecorded = false
        links.succeeds = true
        #expect(setup.handOff(state.printFile!) == .opened)
        try FileManager.default.removeItem(at: folder)
        #expect(setup.handOff(state.printFile!) == .fileIsGone)
        #expect(links.opened.count == 3)
    }

    @Test func withoutBambuConnectTheWindowSaysHowToGetIt() async throws {
        let (state, folder) = try SetupFixtures.printReady()
        defer { try? FileManager.default.removeItem(at: folder) }
        let links = FakeLinkOpener()
        await withShared(SetupFixtures.setup(missing: [.bambuConnect], links: links)) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design))
            #expect(Controls.words(in: window.window).contains("Bambu Connect was not found on this Mac"))
            #expect(!Controls.press("Send to Bambu Connect", in: window.window))
            #expect(links.opened.isEmpty)
            #expect(Controls.press("Open Bambu Lab’s Page", in: window.window))
            #expect(links.opened == [ExternalTool.bambuConnect.page])
        }
    }

    // MARK: the figures

    @Test func aPrintInTwoColoursHasALineForEach() async throws {
        let state = DesignFixtures.tray()
        SetupFixtures.twoColours(state)
        let window = await TestWindow(state, layout: WindowLayout(segment: .design))
        var words = Controls.words(in: window.window)
        #expect(words.contains("Bambu PLA Basic") && words.contains("30.1 g · 32.5 ft"))
        #expect(words.contains("Bambu PLA Matte") && words.contains("6.1 g · 6.6 ft"))
        state.units = .metric
        await window.settle()
        words = Controls.words(in: window.window)
        #expect(words.contains("30.1 g · 9.92 m"))
    }

    // MARK: pictures

    enum Scene: String, CaseIterable { case printSummary, handoff, handoffRecorded, connectMissing }

    @Test(arguments: Scene.allCases, [false, true])
    func matchesItsReference(scene: Scene, dark: Bool) async throws {
        let (state, folder) = try SetupFixtures.printReady()
        defer { try? FileManager.default.removeItem(at: folder) }
        SetupFixtures.twoColours(state)
        if scene == .printSummary { state.printFile = nil }
        let setup = SetupFixtures.setup(missing: scene == .connectMissing ? [.bambuConnect] : [], recorded: scene == .handoffRecorded)
        try await withShared(setup) {
            let window = await TestWindow(state, layout: WindowLayout(segment: .design), dark: dark)
            if scene == .handoff || scene == .handoffRecorded {
                #expect(Controls.press("Send to Bambu Connect", in: window.window))
                await window.settle()
            }
            try await expectReference("\(scene.rawValue)-\(dark ? "dark" : "light")", settle: window.settle, picture: window.picture)
        }
    }
}
