import AppKit
import Core
import DesignDocument
import Foundation
import ImageIO
import TestSupport
import Testing

@testable import Session

/// Pictures the user attaches, and the outlines traced from them, which a design reads beside its
/// code and the document keeps. The pictures are stand-ins that the fake engine never decodes.
@MainActor @Suite struct PictureTests {
    private static let traced = Script.block(50, 50, 3, extra: "logo = outlines.load(\"logo.outline.json\")")

    private func picture(_ name: String, in bench: Bench) throws -> URL {
        let file = bench.folder.appending(component: name)
        try Data("generated".utf8).write(to: file)
        return file
    }

    private func sent(_ bench: Bench, session: Int = 0) async -> String? {
        await bench.launcher.sessions[session].notes.compactMap { if case .prompt(let text) = $0 { text } else { nil } }.last
    }

    private func toolResults(_ bench: Bench) async -> [ToolResult] {
        await bench.launcher.sessions[0].notes.compactMap { if case .tool(_, let result) = $0 { result } else { nil } }
    }

    /// A first turn that traces the attached logo and builds a part from it, and a second that
    /// makes a part without it.
    private func tracedThenPlain() async throws -> Bench {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.call(AgentTools.trace, ["picture": "./attachments/logo.png", "width_mm": 50]),
             Script.write(Self.traced), Script.build, Script.say("A 1.97 in badge."), Script.ended()],
            [Script.write(Script.block(60, 20, 5)), Script.build, Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        bench.session.send(Prompt("A badge of this logo, 50 mm wide", attachments: [try picture("logo.png", in: bench)]))
        try await bench.settle()
        try await bench.turn("Make it a plain bar instead")
        return bench
    }

    // MARK: what the agent is told

    @Test func aPictureIsPointedOutWithTheToolEachAgentLooksWith() async throws {
        for agent in AgentKind.allCases {
            let script = try Script.session(agent, turns: [[Script.started("s"), Script.ended()]])
            let bench = try Bench(scripts: [script])
            if agent != bench.state.agent { bench.session.selectAgent(agent) }
            let files = [try picture("Logo.PNG", in: bench), try picture("notes.txt", in: bench)]
            bench.session.send(Prompt("A keychain of this", attachments: files))
            try await bench.settle()
            let viewer = agent == .claude ? "Read" : "view_image"
            let reader = agent == .claude ? "which you can open with Read" : "which you can read in the shell"
            #expect(await sent(bench) == """
                A keychain of this

                Attached picture: ./attachments/Logo.PNG. Look at it with \(viewer), then read PICTURE-GUIDE.md here: \
                trace a logo or drawing with 3dpo_trace, never redraw it by eye.
                Attached files, \(reader): ./attachments/notes.txt
                """)
        }
    }

    @Test func filesThatAreNotPicturesAreOnlyListed() async throws {
        let script = try Script.session(turns: [[Script.started("s"), Script.ended()]])
        let bench = try Bench(scripts: [script])
        bench.session.send(Prompt("Read this", attachments: [try picture("sizes.pdf", in: bench)]))
        try await bench.settle()
        #expect(await sent(bench) == "Read this\n\nAttached files, which you can open with Read: ./attachments/sizes.pdf")
    }

    @Test func aPhonePhotoIsCopiedAsAJPEGTheRightWayUp() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.ended()]])])
        let context = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let photo = bench.folder.appending(component: "IMG_1.HEIC")
        let file = try #require(CGImageDestinationCreateWithURL(photo as CFURL, "public.heic" as CFString, 1, nil))
        // Held upright: the sensor's rows are the photo's columns.
        CGImageDestinationAddImage(file, try #require(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(file))

        bench.session.send(Prompt("A new one of these", attachments: [photo]))
        try await bench.settle()
        #expect(try #require(await sent(bench)).contains("Attached picture: ./attachments/IMG_1.jpg."))
        let copy = try #require(NSBitmapImageRep(data: try Data(contentsOf: bench.session.folder.url.appending(path: "attachments/IMG_1.jpg"))))
        #expect((copy.pixelsWide, copy.pixelsHigh) == (40, 80))
    }

    @Test func aDrawingInSVGIsThereForTheTraceBesideAPictureOfIt() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.ended()]])])
        let logo = bench.folder.appending(component: "logo.svg")
        let drawing = Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect x="5" width="10" height="10"/></svg>"#.utf8)
        try drawing.write(to: logo)
        bench.session.send(Prompt("A keychain of this", attachments: [logo]))
        try await bench.settle()
        let told = try #require(await sent(bench))
        #expect(told.contains("Attached picture: ./attachments/logo.png. Look at it with Read"))
        #expect(told.hasSuffix("""
            ./attachments/logo.png shows the drawing ./attachments/logo.svg. Give 3dpo_trace the drawing, whose own outlines are exact, \
            and the picture only if it refuses the drawing.
            """))
        #expect(try Data(contentsOf: bench.session.folder.url.appending(path: "attachments/logo.svg")) == drawing)
        let copy = try #require(NSBitmapImageRep(data: try Data(contentsOf: bench.session.folder.url.appending(path: "attachments/logo.png"))))
        #expect((copy.pixelsWide, copy.pixelsHigh) == (2048, 1024))
        #expect(copy.colorAt(x: 100, y: 500)?.alphaComponent == 0)
        #expect(copy.colorAt(x: 1024, y: 500)?.alphaComponent == 1)
    }

    @Test func aDrawingAndItsPictureKeepOneNameWhenEitherIsTaken() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.ended()]])])
        let logo = bench.folder.appending(component: "logo.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="20" height="10"><rect width="10" height="10"/></svg>"#.utf8).write(to: logo)
        bench.session.send(Prompt("A keychain of this", attachments: [try picture("logo.png", in: bench), logo]))
        try await bench.settle()
        #expect(try #require(await sent(bench)).contains("./attachments/logo 2.png shows the drawing ./attachments/logo 2.svg."))
    }

    @Test func aDrawingTheSystemCannotDrawIsStillGiven() async throws {
        let bench = try Bench(scripts: [try Script.session(turns: [[Script.started("s"), Script.ended()]])])
        bench.session.send(Prompt("A keychain of this", attachments: [try picture("logo.svg", in: bench)]))
        try await bench.settle()
        #expect(await sent(bench) == "A keychain of this\n\nAttached files, which you can open with Read: ./attachments/logo.svg")
    }

    // MARK: tracing

    @Test func theAgentTracesAPictureAndTheDocumentKeepsTheOutline() async throws {
        let bench = try await tracedThenPlain()
        #expect(await bench.engine.traces == [TraceRequest(picture: "./attachments/logo.png", size: .width(50))])
        let answer = try #require(await toolResults(bench).first)
        #expect(!answer.isError)
        #expect(answer.text.hasPrefix("Traced the dark parts of logo.png: 1 piece with 0 holes, 50 x 50 mm.\nWrote logo.outline.json beside part.py."))
        #expect(bench.package.sourceFileNames == ["logo.outline.json"])
        #expect(bench.iterations.map(\.kind) == [.agent, .agent])
        #expect(bench.iterations.allSatisfy { !$0.checksFailed })
        #expect(Words.tool(AgentTools.qualifiedName(AgentTools.trace), ["picture": "./attachments/logo.png"]) == ("Tracing logo.png", "Traced logo.png"))
    }

    @Test func theOutlineIsKeptThroughSavingReopeningAndGoingBack() async throws {
        let bench = try await tracedThenPlain()
        let kept = try #require(bench.package.sourceFile("logo.outline.json"))

        // The working folder is gone, as it may be while the document is closed.
        let again = try await bench.reopened(removingWorkingFolder: true)
        try await again.settle()
        #expect(again.package.sourceFile("logo.outline.json") == kept)
        let outline = again.workingFolder.appending(components: "designs", "block", "logo.outline.json")
        #expect(try Data(contentsOf: outline) == kept)

        // Looking at the iteration that read it builds it again, beside the design.
        let first = again.iterations[0].id
        again.session.preview(first)
        try await again.settle()
        #expect(again.state.activity.phase != .failed)
        again.session.preview(nil)

        again.session.goBack()
        try await again.settle()
        #expect(again.iterations.map(\.kind) == [.agent, .agent, .restore])
        #expect(again.package.code == Self.traced)
        #expect(again.state.buildError == nil)
        #expect(again.state.activity.phase != .failed)
    }

    @Test func anOutlineTheAgentWroteItselfIsKeptAndNeverReplaced() async throws {
        let first = #"{"format":1,"picture":"star.png","width":20,"height":20,"shapes":[]}"#
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(first, to: "designs/block/star.outline.json"),
             Script.write("not an outline", to: "designs/block/junk.outline.json"),
             Script.write(Script.block(20, 20, 3, extra: "star = outlines.load(\"star.outline.json\")")), Script.ended()],
            [Script.write(#"{"format":1,"shapes":[]}"#, to: "designs/block/star.outline.json"), Script.write(Script.block(30, 20, 3)), Script.ended()],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A star")
        #expect(bench.package.sourceFileNames == ["star.outline.json"])
        try await bench.turn("Wider")
        #expect(bench.package.sourceFile("star.outline.json") == Data(first.utf8), "the first iteration reads it")
    }

    @Test func anOutlineFromATurnTheUserWentBackPastIsNotKept() async throws {
        let script = try Script.session(turns: [
            [Script.started("s"), Script.write(Script.block()), Script.build, Script.ended()],
            [Script.write(#"{"format":1,"shapes":[]}"#, to: "designs/block/logo.outline.json"), .step(.awaitCancel), Script.ended(.cancelled)],
        ])
        let bench = try Bench(scripts: [script])
        try await bench.turn("A block")
        while await bench.launcher.sessions[0].isBusy { try await Task.sleep(for: .milliseconds(2)) }
        let old = try DesignPackage(fileWrapper: bench.package.fileWrapper())
        bench.session.send(Prompt("Trace it"))
        try await bench.wait("the outline to be written") {
            FileManager.default.fileExists(atPath: bench.workingFolder.appending(components: "designs", "block", "logo.outline.json").path)
        }
        bench.session.restoreVersion(old)
        try await bench.settle()
        #expect(bench.package.sourceFileNames == [])
    }

    @Test(arguments: [
        JSONValue.object(["width_mm": 50]), ["picture": "./attachments/logo.png"],
        ["picture": "./attachments/logo.png", "width_mm": 50, "height_mm": 20], ["picture": "./attachments/logo.png", "width_mm": "50 mm"],
        ["picture": "./attachments/logo.png", "width_mm": -5], ["picture": "./attachments/logo.png", "width_mm": 50, "invert": "yes"],
        ["picture": "./attachments/logo.png", "width_mm": 50, "transparency": "clear"],
    ])
    func aTraceThatMakesNoSenseIsRefused(arguments: JSONValue) async throws {
        let script = try Script.session(turns: [[Script.started("s"), Script.call(AgentTools.trace, arguments), Script.ended()]])
        let bench = try Bench(scripts: [script])
        try await bench.turn("Trace it")
        #expect(await toolResults(bench).first?.isError == true)
        #expect(await bench.engine.traces.isEmpty)
    }

    @Test func aModelCanBeImportedIntoADesignThatHasAnOutline() async throws {
        let bench = try await tracedThenPlain()
        let file = bench.folder.appending(component: "knob.3mf")
        try Data("generated".utf8).write(to: file)
        bench.session.importModel(from: file)
        try await bench.settle()
        #expect(bench.iterations.last?.kind == .imported)
        #expect(bench.package.sourceFileNames == ["logo.outline.json", "source.stl"])
    }
}
