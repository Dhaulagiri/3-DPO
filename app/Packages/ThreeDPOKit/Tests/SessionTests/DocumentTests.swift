import AppKit
import Core
import CryptoKit
import DesignDocument
import Foundation
import TestSupport
import Testing

@testable import Session

/// The document class itself, driven the way the system drives it: saved, autosaved in place,
/// closed, read again, and reverted to an older version of its file. No window is opened.
@MainActor
@Suite struct DocumentTests {
    static let type = DocumentType.typeIdentifier

    /// A document on the bench, with what its session was given.
    @MainActor
    struct Desk {
        let document: SessionDocument
        let launcher: ScriptedAgentLauncher
        let engines: Engines
        let folder: URL

        var session: Session { document.session }
        var package: DesignPackage { document.session.package }
        var file: URL { folder.appending(component: "Design.3dpo") }

        func settle(_ location: SourceLocation = #_sourceLocation) async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while session.isBusy {
                if ContinuousClock.now > deadline {
                    Issue.record("Timed out waiting for the design to settle", sourceLocation: location)
                    throw Bench.TimedOut()
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        func turn(_ text: String, _ location: SourceLocation = #_sourceLocation) async throws {
            session.send(Prompt(text))
            try await settle(location)
        }
    }

    /// A new, untitled document.
    private func desk(_ fixtures: String..., in folder: URL? = nil, picture: Bool = false) throws -> Desk {
        let folder = try folder ?? Fixtures.temporaryFolder("document")
        let launcher = ScriptedAgentLauncher(try fixtures.map(Fixtures.scriptedSession))
        let engines = Engines(faces: false)
        let environment = Bench.environment(in: folder, agents: launcher, engines: engines, picture: picture)
        let document = TestDocument(environment: environment)
        return Desk(document: document, launcher: launcher, engines: engines, folder: folder)
    }

    /// The document at `file`, opened as the system opens one.
    private func opened(_ file: URL, _ fixtures: String..., in folder: URL) async throws -> Desk {
        let desk = try desk(in: folder)
        let launcher = ScriptedAgentLauncher(try fixtures.map(Fixtures.scriptedSession))
        let environment = Bench.environment(in: folder, agents: launcher, engines: desk.engines)
        let document = TestDocument(environment: environment)
        try document.read(from: file, ofType: Self.type)
        document.fileURL = file
        document.fileType = Self.type
        document.fileModificationDate = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        document.session.start()
        let opened = Desk(document: document, launcher: launcher, engines: desk.engines, folder: folder)
        try await opened.settle()
        return opened
    }

    /// Every file in a package: its path, its size and a hash of what is in it.
    private func contents(of package: URL) throws -> [String: String] {
        var found: [String: String] = [:]
        // The temporary folder is reached through a link, and the enumerator gives real paths.
        let package = package.resolvingSymlinksInPath()
        let files = FileManager.default.enumerator(at: package, includingPropertiesForKeys: [.isRegularFileKey])!
        for case let file as URL in files where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            let data = try Data(contentsOf: file)
            let path = file.resolvingSymlinksInPath().path.replacing(package.path + "/", with: "")
            found[path] = "\(data.count) " + SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
        }
        return found
    }

    // MARK: a new document

    @Test func aNewDocumentIsUntitledUntilItsFirstPromptNamesIt() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        #expect(desk.document.displayName == "Untitled")
        #expect(!desk.document.isDocumentEdited)

        try await desk.turn(firstPrompt)

        #expect(desk.document.displayName == "Block")
        #expect(desk.session.state.title == "Block")
        #expect(desk.document.isDocumentEdited)
        #expect(desk.session.package.history.count == 1)
        #expect(desk.document.undoManager?.undoActionName == "Agent Change")
    }

    @Test func aNewDocumentWithNothingMadeInItHasNothingToSave() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        try await desk.settle()
        desk.session.setWindow(.object(["sidebarShown": .bool(true)]))
        desk.session.selectModel("opus")
        #expect(!desk.document.isDocumentEdited, "closing it should not offer to save it")

        try await desk.turn(firstPrompt)
        #expect(desk.document.isDocumentEdited)
    }

    @Test func aSavedDocumentKeepsItsFilesName() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        try await desk.turn(firstPrompt)
        try await desk.settle()
        #expect(desk.document.displayName == "Design")
        #expect(desk.session.state.title == "Design")
    }

    // MARK: save, close, open

    @Test func aDocumentSavedClosedAndOpenedAgainShowsTheSameHistoryAndConversation() async throws {
        let desk = try desk("block-claude", picture: true)
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        #expect(!desk.document.isDocumentEdited)
        #expect(desk.document.fileURL == desk.file)

        // The second turn reaches the file by autosave in place, as it does in the app.
        try await desk.turn("Make the hole 8 mm.")
        #expect(desk.document.isDocumentEdited)
        #expect(desk.document.hasUnautosavedChanges)
        try await desk.document.autosaveNow()
        #expect(!desk.document.hasUnautosavedChanges)
        let (history, transcript, record) = (desk.package.history, desk.package.transcript, desk.session.record)
        desk.document.close()
        await desk.session.close()

        let again = try await opened(desk.file, "block-claude-resumed", in: desk.folder)
        #expect(again.package.history == history)
        #expect(again.package.transcript == transcript)
        #expect(again.session.state.iterations == history)
        #expect(again.session.state.transcript == transcript)
        #expect(again.session.state.previews.count == 2)
        #expect(again.session.record == record)
        #expect(again.session.state.size == [40, 20, 10])
        #expect(again.session.state.title == "Design")
        #expect(!again.document.isDocumentEdited, "opening a document does not edit it")
        #expect(again.document.undoManager?.canUndo == false, "undo does not cross a close; the history does")

        // And the agent picks up where it was.
        try await again.turn("What did I first ask you to make?")
        #expect(again.launcher.launches.first?.resumeSessionID == TurnTests.recordedSession)
        #expect(again.launcher.launches.first?.workingFolder == desk.folder.appending(components: "work", record.workingFolder.uuidString))
        #expect(again.package.history.count == 2)
        #expect(again.document.isDocumentEdited, "the conversation went on")
    }

    @Test func whatIsSavedSaysHowToCarryOnAndNothingAboutThisMac() async throws {
        let desk = try desk("block-claude", picture: true)
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)

        let saved = try contents(of: desk.file)
        for name in ["Info.json", "design/part.py", "conversation.jsonl", "history/index.json", "printer.toml", "Session.json", "QuickLook/Preview.png"] {
            #expect(saved[name] != nil, "\(name) is in the package")
        }
        let record = try JSONDecoder().decode(SessionRecord.self, from: Data(contentsOf: desk.file.appending(component: "Session.json")))
        #expect(record == desk.session.record)
        #expect(record.agentSessions == [.claude: TurnTests.recordedSession])
        // The working folder is named by an id, not by where it is.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        for name in ["Session.json", "printer.toml", "conversation.jsonl"] {
            let text = try String(contentsOf: desk.file.appending(path: name), encoding: .utf8)
            #expect(!text.contains(home))
            #expect(!text.contains(desk.folder.path))
        }
    }

    @Test func aFolderWhereTheRecordShouldBeIsReplacedByTheRecord() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        await desk.session.close()
        let record = desk.file.appending(component: PackageLayout.session)
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: record.appending(component: "x"))

        let again = try await opened(desk.file, in: desk.folder)
        #expect(again.package.history == desk.package.history, "the design itself is not damaged")
        #expect(again.session.record.agentSessions.isEmpty)
        again.session.setKept(true, for: again.package.history[0].id)
        try await again.document.autosaveNow()
        #expect(try JSONDecoder().decode(SessionRecord.self, from: Data(contentsOf: record)) == again.session.record)
    }

    @Test func nothingWritesIntoTheOpenPackageButTheDocument() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        let before = try contents(of: desk.file)

        // A turn, a parameter change, a selection, going back, an undo, a print file.
        try await desk.turn("Make the hole 8 mm.")
        desk.session.setParameter("HEIGHT", to: .number(14))
        try await desk.settle()
        desk.session.selectFace(FacePick(face: 5))
        desk.session.goBack()
        try await desk.settle()
        desk.document.undoManager?.undo()
        try await desk.settle()
        #expect(desk.package.history.count == 4)

        #expect(try contents(of: desk.file) == before, "the file is as it was saved until the document saves again")
        #expect(!desk.session.folder.url.path.hasPrefix(desk.file.path), "the agent's folder is outside the package")

        try await desk.document.autosaveNow()
        #expect(try contents(of: desk.file) != before)
    }

    @Test func aSaveWritesOnlyWhatChanged() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        let first = try #require(desk.package.history.first)
        let kept = [PackageLayout.codeFile(hash: first.codeHash), "\(PackageLayout.cacheFolder(for: first.id))/\(PackageLayout.Cached.mesh)"]
        func identities() throws -> [UInt64?] {
            try kept.map { try FileManager.default.attributesOfItem(atPath: desk.file.appending(path: $0).path)[.systemFileNumber] as? UInt64 }
        }
        let before = try identities()
        #expect(!before.contains(nil))

        try await desk.turn("Make the hole 8 mm.")
        try await desk.document.autosaveNow()

        #expect(try identities() == before, "files that did not change are the same files, not copies")
        #expect(desk.package.history.count == 2)
    }

    // MARK: going back to an older version of the file

    @Test func restoringAnOlderVersionOfTheFileAddsAStepAndTheHistoryOnlyGrows() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        // What the system keeps as a version: the package as it was after the first turn.
        let version = desk.folder.appending(component: "Version.3dpo")
        try FileManager.default.copyItem(at: desk.file, to: version)
        try await desk.turn("Make the hole 8 mm.")
        try await desk.document.autosaveNow()
        let (first, second) = (desk.package.history[0], desk.package.history[1])
        let conversation = desk.package.transcript.count

        // Restore in the Versions browser: the system puts the old package in the file's place
        // and tells the document to revert to it.
        _ = try FileManager.default.replaceItemAt(desk.file, withItemAt: version)
        try desk.document.revert(toContentsOf: desk.file, ofType: Self.type)
        try await desk.settle()

        #expect(desk.package.history.count == 3, "nothing made since the old version is lost")
        let restored = desk.package.history[2]
        #expect(restored.kind == .restore)
        #expect(restored.restoredFrom == first.id)
        #expect(restored.parent == second.id)
        #expect(desk.package.code.contains("HOLE_DIAMETER = 6"))
        #expect(desk.session.state.parameters.first { $0.name == "HOLE_DIAMETER" }?.value == .number(6))
        #expect(desk.package.transcript.count > conversation, "the conversation stays, with the step marked in it")
        #expect(desk.document.isDocumentEdited)
        #expect(desk.document.undoManager?.undoActionName == "Go Back to #1")

        // The next save puts the whole history back in the file.
        try await desk.document.autosaveNow()
        let again = try await opened(desk.file, in: desk.folder.appending(component: "second-mac"))
        #expect(again.package.history.map(\.id) == [first.id, second.id, restored.id])
        #expect(again.package.code(of: second.id)?.contains("HOLE_DIAMETER = 8") == true)
        #expect(again.package.transcript == desk.package.transcript)
    }

    @Test func theShapesOfLaterIterationsOutliveGoingBackToAnOlderVersion() async throws {
        let desk = try desk("block-claude")
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        let version = desk.folder.appending(component: "Version.3dpo")
        try FileManager.default.copyItem(at: desk.file, to: version)
        try await desk.turn("Make the hole 8 mm.")
        desk.session.setParameter("HEIGHT", to: .number(14))
        try await desk.settle()
        try await desk.document.autosaveNow()
        let second = desk.package.history[1].id
        desk.document.close()
        await desk.session.close()

        // Opened again, so that the shapes are only on disk, but for the one that is shown.
        let again = try await opened(desk.file, in: desk.folder)
        again.document.prepareToRevert()
        _ = try FileManager.default.replaceItemAt(desk.file, withItemAt: version)
        try again.document.revert(toContentsOf: desk.file, ofType: Self.type)
        try await again.settle()

        #expect(again.package.head != second)
        #expect(again.package.cachedFile(PackageLayout.Cached.mesh, of: second) != nil)
        try await again.document.autosaveNow()
        #expect(try DesignPackage(fileWrapper: FileWrapper(url: desk.file, options: .immediate)).cachedFile(PackageLayout.Cached.mesh, of: second) != nil)
    }

    // MARK: undo

    @Test func undoIsOffWhileATurnRunsAndMovesTheDesignAfterwards() async throws {
        let folder = try Fixtures.temporaryFolder("document")
        let launcher = try ScriptedAgentLauncher(fixtures: "block-claude", pace: .milliseconds(2))
        let document = TestDocument(environment: Bench.environment(in: folder, agents: launcher, engines: Engines(faces: false)))
        let desk = Desk(document: document, launcher: launcher, engines: Engines(faces: false), folder: folder)
        desk.session.start()
        try await desk.turn(firstPrompt)
        let undo = try #require(document.undoManager)
        #expect(undo.canUndo)

        desk.session.send(Prompt("Make the hole 8 mm."))
        #expect(!undo.canUndo, "the menu item is off")
        undo.undo()
        #expect(desk.package.head == desk.package.history[0].id, "and the key does nothing")
        try await desk.settle()
        #expect(desk.package.history.count == 2)

        #expect(undo.canUndo)
        undo.undo()
        try await desk.settle()
        #expect(desk.package.head == desk.package.history[0].id)
        #expect(desk.session.state.parameters.first { $0.name == "HOLE_DIAMETER" }?.value == .number(6))
        #expect(undo.canRedo)
        #expect(document.isDocumentEdited)
    }

    // MARK: export

    @Test func exportingWithoutHistoryLeavesOutEverythingTypedToTheAgent() async throws {
        let desk = try desk("block-claude", picture: true)
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.turn("Make the hole 8 mm.")
        let copy = desk.folder.appending(component: "Copy.3dpo")

        try desk.document.exportWithoutHistory(to: copy)

        let exported = try DesignPackage(fileWrapper: FileWrapper(url: copy, options: .immediate))
        #expect(exported.code == desk.package.code)
        #expect(exported.history.isEmpty)
        #expect(exported.transcript.isEmpty)
        let files = try contents(of: copy)
        #expect(files["Session.json"] == nil, "nor which agent session it came from")
        #expect(files["QuickLook/Preview.png"] != nil)
        #expect(!desk.document.isDocumentEdited || desk.document.fileURL == nil)
    }

    // MARK: files to share

    @Test func theFilesOfADesignAreCopiesUnderItsName() async throws {
        let desk = try desk("block-claude", picture: true)
        desk.session.start()
        #expect(DesignFile.allCases.allSatisfy { !desk.session.state.offers($0) }, "an empty design has none")
        try await desk.turn(firstPrompt)
        let state = desk.session.state
        #expect(state.offers(.design) && state.offers(.designWithoutHistory) && state.offers(.model) && state.offers(.printFile))

        let model = try desk.document.makeFile(.model)
        #expect(model.lastPathComponent == "Block.stl")
        #expect(try Data(contentsOf: model) == Data("solid fake\nendsolid fake\n".utf8))
        let print = try desk.document.makeFile(.printFile)
        #expect(print.lastPathComponent == "Block.gcode.3mf")
        #expect(try Data(contentsOf: print) == Data(contentsOf: #require(state.printFile).file))
        #expect(!desk.document.isDocumentEdited || desk.document.fileURL == nil)

        // In pieces, each bed has a file and the whole object has none.
        desk.session.changeSplit(.chooseCuts)
        await desk.session.idle()
        #expect(!state.offers(.printFile) && !state.bedPrints.isEmpty)
        #expect(throws: (any Error).self) { try desk.document.makeFile(.printFile) }
        let bed = try desk.document.makePrintFile(ofBed: 1)
        #expect(bed.lastPathComponent == "Block bed 1.gcode.3mf")
        #expect(try Data(contentsOf: bed) == Data(contentsOf: #require(state.bedPrints.first).file.file))
        #expect(throws: (any Error).self) { try desk.document.makePrintFile(ofBed: 99) }
        for file in [model, print, bed] { try FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }

    @Test func aSharedDesignIsWholeAndLeavesTheDocumentAsItWas() async throws {
        let desk = try desk("block-claude", picture: true)
        desk.session.start()
        try await desk.turn(firstPrompt)
        try await desk.document.save(to: desk.file, for: .saveAsOperation)
        // Shared with a change that has not been saved yet.
        try await desk.turn("Make the hole 8 mm.")
        let before = try contents(of: desk.file)

        let shared = try desk.document.makeFile(.design)
        defer { try? FileManager.default.removeItem(at: shared.deletingLastPathComponent()) }
        #expect(shared.lastPathComponent == "Design.3dpo")
        let copy = try DesignPackage(fileWrapper: FileWrapper(url: shared, options: .immediate))
        #expect(copy.history == desk.package.history && copy.transcript == desk.package.transcript)
        #expect(try contents(of: desk.file) == before)
        #expect(desk.document.fileURL == desk.file && desk.document.isDocumentEdited)

        let bare = try desk.document.makeFile(.designWithoutHistory)
        defer { try? FileManager.default.removeItem(at: bare.deletingLastPathComponent()) }
        #expect(try DesignPackage(fileWrapper: FileWrapper(url: bare, options: .immediate)).transcript.isEmpty)

        // The next save is still a save of the document, and the copy does not follow it.
        let sent = try contents(of: shared)
        try await desk.document.autosaveNow()
        #expect(try DesignPackage(fileWrapper: FileWrapper(url: URL(filePath: desk.file.path), options: .immediate)).history == desk.package.history)
        #expect(try contents(of: shared) == sent)
    }

    @Test(arguments: [("Tray 1/2: lid", "Tray 1-2- lid"), ("..hidden", "hidden"), ("/", "-"), (" ", "Design")])
    func aFilesNameIsOneTheFinderTakes(name: String, file: String) throws {
        let desk = try desk()
        desk.document.displayName = name
        #expect(desk.document.fileName == file)
    }

    // MARK: closing

    @Test func aVersionThatWasOnlyLookedAtLeavesNoFolderBehind() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        bench.session.preview(nil)
        let folder = bench.workingFolder
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: folder.path + "-print"))
        await bench.session.close(removingWorkingFolder: true)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(!FileManager.default.fileExists(atPath: folder.path + "-print"))
    }

    /// The document the first release saved, which `DesignDocumentTests` keeps and tests more of.
    /// Here it is opened as the system opens one, and what the session kept beside it is read.
    @Test func aDocumentFromTheFirstReleaseOpensWhereItLeftOff() async throws {
        let tests = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let folder = try Fixtures.temporaryFolder("document")
        let file = folder.appending(component: "Design.3dpo")
        try FileManager.default.copyItem(at: tests.appending(path: "DesignDocumentTests/Fixtures/v0.1.0.3dpo"), to: file)

        let old = try await opened(file, in: folder)
        #expect(old.package.history.count == 4)
        let record = old.session.record
        #expect(record.workingFolder == UUID(uuidString: "6F1B2C3D-0000-4000-8000-000000000001"))
        #expect(record.designName == "cable-clip")
        #expect(record.agent == .codex)
        #expect(record.agentSessions == [.claude: "claude-session", .codex: "codex-thread"])
        #expect(record.models == [.claude: "opus"])
        #expect(record.planIsWaiting)
        #expect(record.projectSettings == .designers)
        #expect(record.window == .object(["sidebar": .bool(true), "inspector": .number(280)]))
        #expect(record.copies == 1, "what the first release could not save is as it is in a new design")
    }

    @Test func closingADocumentKeepsItsFolderForNextTime() async throws {
        let bench = try Bench("block-claude")
        try await bench.turn(firstPrompt)
        await bench.session.close()
        #expect(FileManager.default.fileExists(atPath: bench.workingFolder.appending(component: "AGENTS.md").path))
    }
}

/// A document that saves only when a test says so. The system otherwise autosaves an edited
/// document a few seconds after a change, and on a slow machine that lands in the middle of a test.
final class TestDocument: SessionDocument {
    override func scheduleAutosaving() {}
}

extension NSDocument {
    func save(to url: URL, for operation: NSDocument.SaveOperationType) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            save(to: url, ofType: DocumentTests.type, for: operation) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }

    /// What the system's autosave timer does.
    func autosaveNow() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            autosave(withImplicitCancellability: false) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
    }
}
