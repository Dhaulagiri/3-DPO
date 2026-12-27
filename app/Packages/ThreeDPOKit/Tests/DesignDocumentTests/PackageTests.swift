import Core
@testable import DesignDocument
import Foundation
import ImageIO
import Testing
import TestSupport

@MainActor
@Suite final class PackageTests {
    let folder: URL
    let editor = DesignEditor()
    var package: DesignPackage { editor.package }

    init() throws { folder = try Fixtures.temporaryFolder("document") }
    deinit { try? FileManager.default.removeItem(at: folder) }

    // MARK: helpers

    /// Saves the way NSDocument does: a new package beside the old one, then a swap.
    private func save(_ package: DesignPackage, to url: URL) throws {
        let exists = FileManager.default.fileExists(atPath: url.path)
        let new = folder.appending(path: "new-\(UUID().uuidString)")
        try package.fileWrapper().write(to: new, options: .withNameUpdating, originalContentsURL: exists ? url : nil)
        if exists { _ = try FileManager.default.replaceItemAt(url, withItemAt: new) } else { try FileManager.default.moveItem(at: new, to: url) }
    }

    private func save(_ name: String = "Clip.3dpo") throws -> URL {
        let url = folder.appending(path: name)
        try save(package, to: url)
        return url
    }

    /// Through a new `URL` each time: one that was used before remembers the file it saw until the
    /// run loop turns, and `FileWrapper` then finds nothing in a package that was replaced.
    private func open(_ url: URL) throws -> DesignPackage { try DesignPackage(fileWrapper: FileWrapper(url: URL(filePath: url.path))) }

    private func exists(_ path: String, in url: URL) -> Bool { FileManager.default.fileExists(atPath: url.appending(path: path).path) }

    private func names(in path: String, of url: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: url.appending(path: path).path))
    }

    private let mesh = [PackageLayout.Cached.stl: Data(repeating: 2, count: 5000)]

    // MARK: ported from the prototype

    @Test func aRoundTripKeepsTheHistoryButNotUndo() throws {
        let first = editor.agentTurn("clip", code: clip, metrics: metrics(30, 2272), preview: picture(), files: mesh)
        editor.tweak("WIDTH", to: 20)
        let third = try #require(editor.restore(first.id))
        package.append(TranscriptItem(.permission(PermissionCard(id: "p", tool: "Bash", summary: "ls ./", state: .denied))))
        let url = try save()

        let reopened = try open(url)
        #expect(reopened.history == package.history)
        #expect(reopened.transcript == package.transcript)
        #expect(reopened.code == package.code)
        #expect(reopened.head == third.id)
        #expect(reopened.cachedFile(PackageLayout.Cached.stl, of: third.id)?.count == 5000, "a restore shares its source's files")
        #expect(reopened.preview(of: third.id) == package.preview(of: first.id))
        #expect(exists(PackageLayout.quickLookPreview, in: url))
        #expect(!DesignEditor(package: reopened, undoManager: UndoManager()).undoManager.canUndo)
    }

    /// Keeping an iteration used to be called pinning it, and a document still says so.
    @Test func aDocumentWithAPinnedIterationOpensWithItKeptAndIsWrittenAsItWas() throws {
        let first = editor.agentTurn("clip", code: clip)
        let second = editor.tweak("WIDTH", to: 20)
        let url = try save()
        let before = """
            [{"codeHash":"\(first.codeHash)","date":"2026-12-20T10:15:00Z","id":"\(first.id)","kind":"agent","parameters":{},"pinned":true,"summary":"clip","undone":false},
             {"codeHash":"\(second.codeHash)","date":"2026-12-20T10:16:00Z","id":"\(second.id)","kind":"tweak","parameters":{},"parent":"\(first.id)","pinned":false,"summary":"WIDTH 30 → 20","undone":false}]
            """
        let index = url.appending(path: PackageLayout.historyIndex)
        try Data(before.utf8).write(to: index)

        let old = try open(url)
        #expect(old.history.map(\.kept) == [true, false])
        try save(old, to: url)
        #expect(try JSONValue(data: Data(contentsOf: index)) == JSONValue(data: Data(before.utf8)))
        old.setKept(true, for: second.id)
        try save(old, to: url)
        #expect(try JSONValue(data: Data(contentsOf: index)) == JSONValue(data: Data(before.replacing("\"pinned\":false", with: "\"pinned\":true").utf8)))
        #expect(try open(url).history.map(\.kept) == [true, true])
    }

    @Test func aDocumentFromBeforePinsOpensAndIsWrittenAsItWas() throws {
        editor.agentTurn("clip", code: clip)
        let url = try save()
        let before = """
            {"date":"2026-12-20T10:15:00Z","id":"00000000-0000-4000-8000-000000000001","kind":{"user":{"attachments":["sketch.png"],"selection":"Cylindrical face, ⌀4.20 mm hole","text":"Make this hole bigger"}}}
            {"date":"2026-12-20T10:15:09Z","id":"00000000-0000-4000-8000-000000000002","kind":{"assistant":{"text":"done"}}}

            """
        let log = url.appending(path: PackageLayout.conversation)
        try Data(before.utf8).write(to: log)

        let old = try open(url)
        #expect(old.transcript.map(\.kind) == [
            .user(text: "Make this hole bigger", selection: "Cylindrical face, ⌀4.20 mm hole", attachments: ["sketch.png"]), .assistant(text: "done"),
        ])
        #expect(old.transcript.allSatisfy { $0.pinned == nil })
        try save(old, to: url)
        #expect(try String(contentsOf: log, encoding: .utf8) == before, "nothing is added to a request without pins")

        // The next request in it can have pins, and they come back.
        let pinned = PinnedRequest(iteration: old.head, pins: [
            SentPin(number: 1, note: "wider", point: [1, 2, 3.25], normal: [0, 0, 1], label: "Flat face facing +Z", signature: FaceSignature(type: "plane", vector: [0, 0, 3.25, 20, 0, 0, 1, 0])),
            SentPin(number: 2, note: "", point: [4, 5, 6]),
        ])
        old.append(TranscriptItem(.user(text: "Two pins", selection: nil, attachments: []), pinned: pinned))
        try save(old, to: url)
        #expect(try open(url).transcript.last?.pinned == pinned)
        #expect(try open(url).transcript == old.transcript)
    }

    @Test func aDocumentWithItsCacheDeletedStillWorks() throws {
        let first = editor.agentTurn("clip", code: clip, metrics: metrics(30, 2272), preview: picture(), files: mesh)
        editor.tweak("WIDTH", to: 20, preview: picture(shade: 0.9), files: mesh)
        let url = try save()
        try FileManager.default.removeItem(at: url.appending(path: "cache"))
        try FileManager.default.removeItem(at: url.appending(path: "QuickLook"))

        let reopened = try open(url)
        #expect(reopened.history == package.history)
        #expect(reopened.code(of: first.id) == clip)
        #expect(reopened.preview(of: first.id) != nil, "small previews live outside the cache")
        #expect(reopened.cachedFile(PackageLayout.Cached.stl, of: first.id) == nil)
        // Rebuilding puts the files back, and the document saves as usual.
        reopened.attach(cachedFiles: mesh, to: first.id)
        try save(reopened, to: url)
        #expect(try open(url).cachedFile(PackageLayout.Cached.stl, of: first.id) == mesh[PackageLayout.Cached.stl])
    }

    @Test func savingAgainHardLinksUnchangedFiles() throws {
        let first = editor.agentTurn("clip", code: clip, preview: picture(), files: mesh)
        let url = try save()
        let reopened = try open(url)
        DesignEditor(package: reopened, undoManager: UndoManager()).agentTurn("new", code: rewrite)

        func links(_ path: String, in package: URL) throws -> Int {
            try #require(try FileManager.default.attributesOfItem(atPath: package.appending(path: path).path)[.referenceCount] as? Int)
        }
        let unchanged = [
            "\(PackageLayout.cacheFolder(for: first.id))/\(PackageLayout.Cached.stl)",
            PackageLayout.codeFile(hash: first.codeHash), PackageLayout.previewFile(for: first.id),
        ]
        // Twice from one opened document: the second save works from the tree the first one wrote.
        var previous = url
        for name in ["second", "third"] {
            let next = folder.appending(path: name)
            try reopened.fileWrapper().write(to: next, options: .withNameUpdating, originalContentsURL: previous)
            for path in unchanged { #expect(try links(path, in: next) > 1, "\(path) was copied in the \(name) save") }
            #expect(try links(PackageLayout.historyIndex, in: next) == 1)
            previous = next
        }
    }

    @Test func identicalCodeIsStoredOnce() throws {
        for i in 0..<10 { editor.agentTurn("\(i)", code: i.isMultiple(of: 2) ? clip : rewrite) }
        #expect(try names(in: PackageLayout.historyCode, of: save()).count == 2)
    }

    // MARK: the cache

    @Test func onlyTheNewestTenTheKeptAndTheHeadHaveTheirFiles() throws {
        editor.agentTurn("clip", code: clip, preview: picture(), files: mesh)
        editor.tweak("WIDTH", to: 1, preview: picture(), files: mesh)
        let ids = package.history.map(\.id)
        package.setKept(true, for: ids[1])
        for width in 2...13 { editor.tweak("WIDTH", to: width, preview: picture(shade: Double(width) / 20), files: mesh) }

        let url = try save()
        let newest = package.history.suffix(10).map(\.id)
        #expect(try names(in: PackageLayout.cache, of: url) == Set((newest + [ids[1]]).map(\.uuidString)))
        #expect(package.cachedFile(PackageLayout.Cached.stl, of: ids[0]) == nil)
        #expect(try names(in: PackageLayout.historyPreviews, of: url).count == 14, "every iteration keeps its small preview")

        // The same from a document that was read, where the files to drop are on disk.
        let reopened = try open(url)
        #expect(reopened.iteration(ids[1])?.kept == true)
        reopened.setKept(false, for: ids[1])
        try save(reopened, to: url)
        #expect(try names(in: PackageLayout.cache, of: url) == Set(newest.map(\.uuidString)))
        #expect(try open(url).history.count == 14)
    }

    @Test func theHeadKeepsItsFilesHoweverOldItIs() throws {
        let first = editor.agentTurn("clip", code: clip)
        for width in 1...11 { editor.tweak("WIDTH", to: width, files: mesh) }
        for _ in 1...11 { editor.undoManager.undo() }
        #expect(package.head == first.id)
        package.attach(cachedFiles: mesh, to: first.id)
        #expect(try names(in: PackageLayout.cache, of: save()).count == 11)
        // Going back to an old iteration keeps that one's files, which the new step shares.
        let old = package.history[0].id
        editor.undoManager.redo()
        for width in 20...31 { editor.tweak("WIDTH", to: width) }
        let restored = try #require(editor.restore(old))
        package.attach(cachedFiles: mesh, to: restored.id)
        #expect(try names(in: PackageLayout.cache, of: save()) == [old.uuidString])
    }

    @Test func resultsCanArriveAfterTheIteration() throws {
        let first = editor.agentTurn("clip", code: clip)
        package.attach(metrics: metrics(30, 2272), preview: picture(), to: first.id)
        let reopened = try open(save())
        #expect(reopened.iteration(first.id)?.metrics == metrics(30, 2272))
        #expect(reopened.preview(of: first.id) != nil)
    }

    @Test func previewsAreSmall() throws {
        let heic = picture(width: 2000, height: 1000).heic
        let source = try #require(CGImageSourceCreateWithData(heic as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.heic")
        #expect((image.width, image.height) == (512, 256))
        #expect(PreviewImage(imageData: Data("not a picture".utf8)) == nil)
    }

    // MARK: undone iterations across a reopen

    @Test func anIterationUndoneBeforeClosingIsMarkedByTheNextChange() throws {
        editor.agentTurn("clip", code: clip)
        let second = editor.tweak("WIDTH", to: 20)
        editor.undoManager.undo()
        let url = try save()
        let reopened = try open(url)
        #expect(reopened.code == clip)
        DesignEditor(package: reopened, undoManager: UndoManager()).tweak("WIDTH", to: 30)
        #expect(reopened.iteration(second.id)?.undone == true)
        try save(reopened, to: url)
        #expect(try open(url).history.map(\.undone) == [false, true, false])
    }

    // MARK: the other contents

    @Test func printerSettingsAndTheSourceModelAreKept() throws {
        let credit = SourceAttribution(title: "Generated Knob", designer: "Test Designer", licence: "Standard Digital File License")
        package.setPrinterSettings("[printer]\nnozzle = 0.4\n")
        package.setSourceAttribution(credit)
        package.setSourceFile(Data(repeating: 1, count: 100), named: "source.stl")
        let url = try save()
        let reopened = try open(url)
        #expect(reopened.printerSettings == package.printerSettings)
        #expect(reopened.sourceAttribution == credit)
        #expect(reopened.sourceFileNames == ["source.stl"])

        reopened.setSourceFile(Data(repeating: 9, count: 100), named: "source.stl")
        reopened.setPrinterSettings(nil)
        try save(reopened, to: url)
        #expect(try open(url).sourceFile("source.stl") == Data(repeating: 9, count: 100))
        #expect(!exists(PackageLayout.printer, in: url))
    }

    @Test func aTranscriptItemCanBeBroughtUpToDate() throws {
        var item = TranscriptItem(.assistant(text: "Mak"))
        package.append(item, TranscriptItem(.note("n")))
        item.kind = .assistant(text: "Making it")
        #expect(package.update(item))
        #expect(package.log == ["Making it", "n"])
        #expect(!package.update(TranscriptItem(.note("never appended"))))
        #expect(try open(save()).transcript == package.transcript)
    }

    @Test func aNumberThatIsNotFiniteDoesNotStopTheDocumentSaving() throws {
        editor.agentTurn("clip", code: clip, metrics: metrics(.infinity, -.infinity))
        #expect(try open(save()).history == package.history)
    }

    // MARK: export without history

    @Test func exportWithoutHistoryLeavesOutEverythingTheUserTyped() throws {
        editor.agentTurn("a secret prompt", code: clip, preview: picture(), files: mesh)
        editor.tweak("WIDTH", to: 20, preview: picture(shade: 0.9), files: mesh)
        package.setPrinterSettings("nozzle = 0.4\n")
        package.setSourceAttribution(SourceAttribution(title: "Generated Knob"))
        package.setSourceFile(Data(count: 10), named: "source.stl")
        let before = try save()
        let url = folder.appending(path: "Shared.3dpo")
        try package.fileWrapperWithoutHistory().write(to: url, options: [], originalContentsURL: nil)

        #expect(try names(in: "", of: url) == ["Info.json", "design", "conversation.jsonl", "history", "printer.toml", "source", "QuickLook"])
        #expect(try names(in: "history", of: url) == ["index.json"])
        let files = try #require(FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)?.allObjects as? [URL])
        for file in files where !file.hasDirectoryPath {
            #expect(try Data(contentsOf: file).range(of: Data("secret".utf8)) == nil, "\(file.lastPathComponent)")
        }

        let shared = try open(url)
        #expect(shared.code == package.code)
        #expect(shared.history.isEmpty && shared.transcript.isEmpty && shared.head == nil)
        #expect(shared.sourceAttribution?.title == "Generated Knob")
        #expect(shared.sourceFileNames == ["source.stl"])
        // It keeps its picture when saved again, and can be worked on.
        try save(shared, to: url)
        #expect(exists(PackageLayout.quickLookPreview, in: url))
        let sharedEditor = DesignEditor(package: shared, undoManager: UndoManager())
        sharedEditor.tweak("WIDTH", to: 5)
        sharedEditor.undoManager.undo()
        #expect(shared.code == package.code)

        #expect(try open(before).history.count == 2, "the original is untouched")
        #expect(package.history.count == 2)
    }

    // MARK: opening what should not be opened

    @Test func aNewerFormatIsRefused() throws {
        editor.agentTurn("clip", code: clip)
        let url = try save()
        // Its other fields may have changed shape too.
        try Data(#"{"formatVersion": 2, "head": {"branch": 1}}"#.utf8).write(to: url.appending(path: PackageLayout.info))
        #expect(throws: DesignPackageError.newerFormat) { try self.open(url) }
    }

    /// A later app can save what this one has no name for. That is not damage, and the advice for
    /// damage, to go back to an earlier copy, would be wrong.
    @Test func whatALaterAppSavedAndThisOneCannotReadIsNotCalledDamage() throws {
        let first = editor.agentTurn("clip", code: clip)
        let url = try save()
        let conversation = url.appending(path: PackageLayout.conversation)
        let later = #"{"date":"2027-01-01T00:00:00Z","id":"\#(UUID().uuidString)","kind":{"somethingNew":{"_0":1}}}"#
        try Data((String(decoding: try Data(contentsOf: conversation), as: UTF8.self) + later + "\n").utf8).write(to: conversation)
        func info(revision: Int) throws {
            let text = #"{"formatVersion": 1, "revision": \#(revision), "head": "\#(first.id.uuidString)"}"#
            try Data(text.utf8).write(to: url.appending(path: PackageLayout.info))
        }

        try info(revision: PackageLayout.revision + 1)
        #expect(throws: DesignPackageError.newerFormat) { try self.open(url) }
        try info(revision: PackageLayout.revision)
        #expect(throws: DesignPackageError.damaged(file: PackageLayout.conversation)) { try self.open(url) }
    }

    @Test func whatALaterAppSavedAndThisOneCanReadIsOpened() throws {
        let first = editor.agentTurn("clip", code: clip)
        let url = try save()
        let text = #"{"formatVersion": 1, "revision": \#(PackageLayout.revision + 1), "head": "\#(first.id.uuidString)", "new": true}"#
        try Data(text.utf8).write(to: url.appending(path: PackageLayout.info))
        #expect(try open(url).history == package.history)
    }

    // MARK: documents saved by earlier versions

    /// `Fixtures/v0.1.0.3dpo` was saved by the first release's own code and is never written
    /// again. What that release could save, every later one opens.
    @Test func aDocumentFromTheFirstReleaseOpensAndIsSavedAgain() throws {
        let saved = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/v0.1.0.3dpo")
        let url = folder.appending(path: "First.3dpo")
        try FileManager.default.copyItem(at: saved, to: url)

        let old = try open(url)
        #expect(old.history.map(\.kind) == [.agent, .tweak, .restore, .agent])
        #expect(old.head == old.history.last?.id)
        #expect(old.history.map(\.kept) == [false, true, false, false])
        #expect(old.history[2].restoredFrom == old.history[0].id)
        #expect(old.history[0].metrics == metrics(30, 2272))
        #expect(old.code == rewrite)
        #expect(old.code(of: old.history[0].id) == clip)
        #expect(old.transcript.count == 19)
        #expect(old.log.prefix(3) == ["Make a clip for a 7.5 mm cable", "done", "#1"])
        #expect(old.log.contains("Ran a command"))
        #expect(old.log.contains("Change part.py"))
        #expect(old.log.contains("Claude stopped answering."))
        #expect(old.transcript.contains { $0.kind == .user(text: "Make it like the picture", selection: "the top face", attachments: ["sketch.png"]) })
        #expect(old.preview(of: old.history[0].id) != nil)
        #expect(old.preview(of: old.history[2].id) == old.preview(of: old.history[0].id), "a restore shares its source's picture")
        #expect(old.cachedFile(PackageLayout.Cached.stl, of: old.history[1].id) != nil)
        #expect(old.printerSettings?.contains("A1 mini") == true)
        #expect(old.sourceFileNames == ["block.stl"])
        #expect(old.sourceAttribution?.title == "Sample block")
        #expect(old.added.isEmpty)
        #expect(old.split == nil)

        try save(old, to: url)
        let again = try open(url)
        #expect(again.history == old.history)
        #expect(again.transcript == old.transcript)
        #expect(again.code == old.code)
        #expect(again.sourceAttribution == old.sourceAttribution)
    }

    @Test(arguments: [PackageLayout.info, PackageLayout.code, PackageLayout.historyIndex, PackageLayout.conversation])
    func aMissingOrUnreadableFileIsReported(path: String) throws {
        editor.agentTurn("clip", code: clip)
        let url = try save()
        let file = url.appending(path: path)
        try FileManager.default.removeItem(at: file)
        #expect(throws: DesignPackageError.damaged(file: path)) { try self.open(url) }
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(throws: DesignPackageError.damaged(file: path)) { try self.open(url) }
    }

    /// A document can come from anyone. A list that the app would never write is not worked with.
    @Test func aListOfAddedDesignsThatCannotBeRightIsReported() throws {
        editor.agentTurn("clip", code: clip)
        let url = try save(), lid = AddedDesign(name: "Lid", size: [30, 30, 2], filaments: [])
        let index = url.appending(path: PackageLayout.addedIndex)
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        func write(_ designs: [AddedDesign]) throws { try JSONEncoder().encode(designs).write(to: index) }
        try write([lid])
        #expect(try self.open(url).added == [lid])
        var none = lid, tooMany = lid, flat = lid
        (none.count, tooMany.count, flat.size) = (0, .max, [30])
        for wrong in [[lid, lid], [none], [tooMany], [flat]] {
            try write(wrong)
            #expect(throws: DesignPackageError.damaged(file: PackageLayout.addedIndex)) { try self.open(url) }
        }
    }

    /// Where the object is cut is in the document, and in one saved without its history. One that says
    /// what the app never writes is reported.
    @Test func whereTheObjectIsCutIsKeptAndLookedAt() throws {
        editor.agentTurn("clip", code: clip)
        #expect(try open(try save()).split == nil)
        let choice = SplitChoice(cuts: [SplitCut(.z, at: 4), SplitCut(.x, at: 12.5)], pegs: .tight)
        #expect(choice.cuts.map(\.axis) == [.x, .z])
        package.setSplit(choice)
        let url = try save(), file = url.appending(path: PackageLayout.split)
        #expect(try open(url).split == choice)
        #expect(try DesignPackage(fileWrapper: package.fileWrapperWithoutHistory()).split == choice)

        let many = (0..<13).map { SplitCut(.x, at: Double($0) * 10) }
        for wrong in [[], [SplitCut(.x, at: 1), SplitCut(.x, at: 1)], [SplitCut(.x, at: 1e9)], many, many.prefix(4) + [SplitCut(.y, at: 0), SplitCut(.y, at: 9), SplitCut(.z, at: 9)]] {
            try JSONEncoder().encode(SplitChoice(cuts: wrong)).write(to: file)
            #expect(throws: DesignPackageError.damaged(file: PackageLayout.split)) { try self.open(url) }
        }
        for text in [#"{"cuts": [{"axis": "w", "at": 1}], "pegs": "normal"}"#, ##"{"cuts": [{"axis": "x", "at": "#nan"}], "pegs": "normal"}"##, "[]"] {
            try Data(text.utf8).write(to: file)
            #expect(throws: DesignPackageError.damaged(file: PackageLayout.split)) { try self.open(url) }
        }
        package.setSplit(nil)
        #expect(try open(try save()).split == nil)
    }

    /// The next save would otherwise write the history without what could not be read.
    @Test func aHistoryFolderThatCannotBeReadIsReported() throws {
        editor.agentTurn("clip", code: clip)
        let url = try save()
        let wrapper = try FileWrapper(url: URL(filePath: url.path))
        _ = wrapper.fileWrappers?["history"]?.fileWrappers
        try FileManager.default.removeItem(at: url.appending(path: PackageLayout.historyCode))
        #expect(throws: DesignPackageError.damaged(file: PackageLayout.historyCode)) { try DesignPackage(fileWrapper: wrapper) }
    }

    // MARK: the package changing on disk while it is open

    @Test func restoringASystemVersionAddsAStepAndLosesNothing() throws {
        package.setPrinterSettings("nozzle = 0.4\n")
        let first = editor.agentTurn("clip", code: clip, preview: picture(), files: mesh)
        let url = try save()
        let version = folder.appending(path: "version")
        try FileManager.default.copyItem(at: url, to: version)

        editor.tweak("WIDTH", to: 20, preview: picture(shade: 0.9), files: mesh)
        package.setPrinterSettings("nozzle = 0.6\n")
        try save(package, to: url)

        // Reopen so that nothing is in memory that was not read, then let the system put the old
        // package in its place.
        let reopened = try open(url)
        let reopenedEditor = DesignEditor(package: reopened, undoManager: UndoManager())
        try FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: version, to: url)
        let step = reopenedEditor.restoreVersion(try open(url))
        try save(reopened, to: url)

        let result = try open(url)
        #expect(result.history.count == 3)
        #expect(step.kind == .restore && step.restoredFrom == first.id)
        #expect(result.head == step.id)
        #expect(result.code == clip)
        #expect(result.history.allSatisfy { result.code(of: $0.id) != nil && result.preview(of: $0.id) != nil })
        #expect(result.printerSettings == "nozzle = 0.6\n")
        #expect(result.log.count == package.log.count + 1)
    }

    @Test func restoringAVersionWithAnUnknownHeadBringsItsCode() throws {
        editor.agentTurn("clip", code: clip)
        let other = DesignEditor()
        other.agentTurn("other", code: rewrite, metrics: metrics(34, 2600), preview: picture())
        let step = editor.restoreVersion(other.package)
        #expect(package.code == rewrite)
        #expect(step.restoredFrom == nil && step.metrics == metrics(34, 2600))
        #expect(package.preview(of: step.id) != nil)
        editor.undoManager.undo()
        #expect(package.code == clip)
    }

    @Test func sourceThatVanishesFromDiskIsStillSaved() throws {
        let first = editor.agentTurn("clip", code: clip, preview: picture())
        let url = try save()
        let reopened = try open(url)
        try FileManager.default.removeItem(at: url.appending(path: "history"))
        try save(reopened, to: url)
        let result = try open(url)
        #expect(result.code(of: first.id) == clip)
        #expect(result.preview(of: first.id) != nil)
    }

    // MARK: speed

    /// The limit is 100 ms, and this measures the work that opening takes: the time its
    /// thread had a processor. Opening does it all on one thread and on an idle Mac waits for
    /// nothing, so there it is the time the user waits. On a busy one only the waiting grows, five
    /// times over with 30 programs running, and that says nothing about the app.
    @Test func aHundredIterationsOpenQuickly() throws {
        for i in 0..<100 {
            for step in 0..<4 {
                package.append(TranscriptItem(.activity(ToolActivity(
                    toolID: "\(i)-\(step)", tool: "Edit", running: "Editing the design", done: "Edited the design", state: .ok))))
            }
            let files = [
                PackageLayout.Cached.stl: Data(repeating: UInt8(i), count: 120_000),
                PackageLayout.Cached.step: Data(repeating: UInt8(i), count: 75_000),
                PackageLayout.Cached.mesh: Data(repeating: UInt8(i), count: 100_000),
            ]
            let code = setting("WIDTH", to: i, in: clip)
            // About the size of a real part's preview; the bytes are never decoded here.
            let preview = PreviewImage(stored: Data((0..<18_000).map { UInt8(truncatingIfNeeded: $0 &* (i + 3)) }))
            editor.agentTurn("prompt \(i)", code: code, metrics: metrics(30, Double(i)), preview: preview, files: files)
        }
        let url = try save()
        #expect(try open(url).history.count == 100)
        let clock = ContinuousClock()
        var working: [Duration] = [], waiting: [Duration] = []
        for _ in 0..<20 {
            let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let passed = try clock.measure { _ = try self.open(url) }
            working.append(.nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started)))
            waiting.append(passed - working.last!)
        }
        // The end of the quickest quarter: a slower processor core only ever adds time.
        let quick = working.sorted()[4], waited = waiting.sorted()[4]
        let saving = try clock.measure { try save(package, to: url) }
        print("100 iterations: opened with \(quick) of work and \(waited) of waiting, saved again in \(saving)")
        #expect(quick < .milliseconds(100))
    }

    // MARK: Quick Look

    @Test func quickLookSeesThePictureAndTheIterationTheDesignIsAt() throws {
        let first = editor.agentTurn("clip", code: clip, metrics: metrics(30, 2272), preview: picture(shade: 0.2))
        editor.tweak("WIDTH", to: 20, metrics: metrics(34, 2500), preview: picture(shade: 0.8))
        editor.undoManager.undo()
        let glance = PackageGlance(of: try save())
        #expect(glance.iteration == first)
        #expect(glance.picture != nil && glance.picture == package.preview(of: first.id).flatMap(PreviewImage.png(fromStored:)))
    }

    @Test func aDarkPictureIsKeptBesideTheOtherAndAnOlderDocumentHasNone() throws {
        let dark = PreviewImage(stored: picture(shade: 0.8).heic, dark: picture(shade: 0.1).heic)
        let first = editor.agentTurn("clip", code: clip, metrics: metrics(30, 2272), preview: dark)
        let second = editor.tweak("WIDTH", to: 20, metrics: metrics(34, 2500), preview: picture(shade: 0.5))
        let third = try #require(editor.restore(first.id))
        let url = try save()
        #expect(try names(in: PackageLayout.historyPreviews, of: url).count == 3)
        #expect(PackageGlance(of: url).darkPicture == dark.dark, "a restore shows the picture of what it brought back")

        let reopened = try open(url)
        #expect(reopened.preview(of: first.id) == dark.heic && reopened.darkPreview(of: first.id) == dark.dark)
        #expect(reopened.preview(of: second.id) != nil && reopened.darkPreview(of: second.id) == nil)
        #expect(reopened.darkPreview(of: third.id) == dark.dark)
    }

    @Test func quickLookMakesDoWithWhatThereIs() throws {
        editor.agentTurn("clip", code: clip, metrics: metrics(30, 2272), preview: picture())
        let bare = folder.appending(path: "Bare.3dpo")
        try package.fileWrapperWithoutHistory().write(to: bare, originalContentsURL: nil)
        #expect(PackageGlance(of: bare).picture != nil && PackageGlance(of: bare).iteration == nil)

        let newer = try save()
        try Data(#"{"formatVersion": 99, "head": null}"#.utf8).write(to: newer.appending(path: PackageLayout.info))
        #expect(PackageGlance(of: newer).picture != nil && PackageGlance(of: newer).iteration == nil)

        let nothing = PackageGlance(of: folder.appending(path: "None.3dpo"))
        #expect(nothing.picture == nil && nothing.iteration == nil)
    }
}
