import Core
@testable import EngineBridge
import Foundation
import TestSupport
import Testing

/// The toolkit in this repository, for tests against its worker. They are skipped when the
/// repository has no Python environment.
enum Toolkit {
    static let repository: URL = {
        var folder = URL(filePath: #filePath)
        for _ in 0..<6 { folder.deleteLastPathComponent() }
        return folder
    }()

    static let hasWorker: Bool = {
        guard FileManager.default.isExecutableFile(atPath: configuration.python!.path) else { return false }
        let probe = Process()
        probe.executableURL = configuration.python
        probe.arguments = ["-I", "-c", "import importlib.util as u, sys; sys.exit(u.find_spec('threedpo.worker') is None)"]
        guard (try? probe.run()) != nil else { return false }
        probe.waitUntilExit()
        return probe.terminationStatus == 0
    }()

    static let canSlice: Bool = {
        guard hasWorker, case .found = configuration.status(of: .bambuStudio) else { return false }
        return true
    }()

    static let configuration = EngineConfiguration.standard(environment: ["THREEDPO_ROOT": repository.path])

    /// Runs a test on a copy of the cable clip in a temporary folder. Unless it asks for another
    /// builder, the engine is made as the app makes it.
    static func withEngine(
        builderRole: WorkerClient.Role? = nil, configure: (inout EngineConfiguration) -> Void = { _ in },
        _ test: (WorkerEngine) async throws -> Void
    ) async throws {
        let folder = try Fixtures.temporaryFolder("toolkit-worker")
        defer { try? FileManager.default.removeItem(at: folder) }
        let design = DesignLocation(workingFolder: folder, name: "cable-clip")
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: repository.appending(path: "printer.toml"), to: folder.appending(component: "printer.toml"))
        try FileManager.default.copyItem(at: repository.appending(path: "designs/cable-clip/part.py"), to: design.script)

        var configuration = configuration
        configure(&configuration)
        let engine = builderRole.map { WorkerEngine(design: design, configuration: configuration, builderRole: $0) }
            ?? WorkerEngine(design: design, configuration: configuration)
        let result: Result<Void, any Error>
        do { result = .success(try await test(engine)) } catch { result = .failure(error) }
        await engine.shutdown()
        try result.get()
    }
}

@Suite(.serialized) struct ToolkitWorkerTests {
    @Test(.enabled(if: Toolkit.hasWorker, "the repository has no Python environment: run `uv sync`"))
    func buildsTheCableClip() async throws {
        try await Toolkit.withEngine { engine in
            let list = try await engine.parameters()
            #expect(list.parameters.first { $0.name == "WIDTH" }?.value == .number(16))

            guard case .built(let live) = try await engine.liveRebuild(overrides: ["WIDTH": .number(20)]) else {
                Issue.record("the live rebuild failed")
                return
            }
            #expect(abs(live.size[1] - 20) < 0.01)
            #expect(live.mesh.isCAD)

            // a value that does not build, then one that does
            guard case .doesNotBuild(let failure) = try await engine.liveRebuild(overrides: ["CORNER_RADIUS": .number(400)]) else {
                Issue.record("an impossible corner built")
                return
            }
            #expect(!failure.message.isEmpty)

            guard case .built(let report) = try await engine.fullBuild(BuildOptions(renderPreview: true)) else {
                Issue.record("the full build failed")
                return
            }
            #expect(!report.checksFailed, "\(report.checks)")
            #expect(abs(report.size[1] - 16) < 0.01)
            #expect(FileManager.default.fileExists(atPath: report.stl.path))
            #expect(FileManager.default.fileExists(atPath: try #require(report.preview).path))
            #expect(report.parameterEffects.isEmpty == false)

            let cylinder = try #require(report.mesh.faces.first { $0.type == "cylinder" })
            let reference = try await engine.describeFace(FacePick(face: cylinder.index))
            #expect(reference.signature.type == "cylinder")
            #expect(report.faces.count == report.mesh.faces.count)
            #expect(report.faces[cylinder.index].label == reference.label)
            #expect(try await engine.resolve(reference.signature) == cylinder.index)

            // A pin on its underside, in the toolkit's words.
            let bottom = try #require(report.faces.firstIndex { $0.label == "Flat face facing -Z" && $0.place.contains(", 0.0) mm") })
            let spot = try #require(try await engine.describeSpot(FacePick(face: bottom, point: [-14, 0, 0], normal: [0, 0, -1])))
            #expect(spot.description.contains("1.00 mm from the left edge"), "\(spot.description)")
            #expect(spot.description.contains("- parameters that move this face: "), "\(spot.description)")

            #expect(try await engine.help(for: "CounterSinkHole").contains("CounterSinkHole"))

            try await engine.apply(overrides: ["WIDTH": .number(18)])
            let written = try await engine.parameters()
            #expect(written.parameters.first { $0.name == "WIDTH" }?.value == .number(18))

            // The clip has no front until its code marks one.
            #expect(report.mesh.front == nil && live.mesh.front == nil)
            let script = engine.design.script, code = try String(contentsOf: script, encoding: .utf8)
            try (code + "\nFRONT = \"+X\"\n").write(to: script, atomically: true, encoding: .utf8)
            guard case .built(let marked) = try await engine.liveRebuild(overrides: [:]) else {
                Issue.record("the clip with a front did not build")
                return
            }
            #expect(marked.mesh.front == .plusX)
            try (code + "\nFRONT = \"forward\"\n").write(to: script, atomically: true, encoding: .utf8)
            guard case .failed(let refused) = try await engine.fullBuild(BuildOptions()) else {
                Issue.record("a front that is no side was taken")
                return
            }
            #expect(refused.message.contains("FRONT is 'forward'. It must be the side"))
        }
    }

    @Test(.enabled(if: Toolkit.canSlice, "needs threedpo.worker and Bambu Studio"))
    func buildsAndSlicesTwoColoursAsThePrinterSettingsHaveThem() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        try await Toolkit.withEngine(configure: { $0.bambuStudio = slicer.app }) { engine in
            try """
                from build123d import *
                HEIGHT = 5
                EXPECT = {"size": (40, 20, HEIGHT), "volume": (790 * HEIGHT, 810 * HEIGHT)}
                eye = Pos(0, 0, HEIGHT - 0.4) * Cylinder(5, 0.8)
                block = Pos(0, 0, HEIGHT / 2) * Box(40, 20, HEIGHT) - eye
                block.label, block.color = "block", Color("white")
                eye.label, eye.color = "left eye", Color("red")
                part = Compound(children=[block, eye])
                """.write(to: engine.design.script, atomically: true, encoding: .utf8)
            let file = engine.design.workingFolder.appending(component: "printer.toml")
            let toml = try String(contentsOf: file, encoding: .utf8)
            var settings = try #require(PrinterSettings(toml: toml))
            settings.bodies = ["left eye": BodyChoice(colour: "#0000FF", filament: "Bambu PLA Matte")]
            try settings.written(into: toml).write(to: file, atomically: true, encoding: .utf8)

            guard case .built(let live) = try await engine.liveRebuild(overrides: [:]),
                  case .built(let report) = try await engine.fullBuild(BuildOptions()) else {
                Issue.record("the design did not build")
                return
            }
            let bodies = [
                DesignBody(label: "block", colour: "#FFFFFF", designColour: "#FFFFFF", slot: 1),
                DesignBody(label: "left eye", colour: "#0000FF", designColour: "#FF0000", slot: 2),
            ]
            #expect(!report.checksFailed, "\(report.checks)")
            #expect(live.bodies == bodies && report.bodies == bodies)
            #expect(live.colourCost?.changes == 4 && live.colourCost == report.colourCost)
            #expect(report.checks.first { $0.name == ColourCost.check }?.status == .ok)
            #expect(report.filaments.map(\.name) == ["Bambu PLA Basic", "Bambu PLA Matte"])
            #expect(report.mesh.bodies == bodies.map { .init(label: $0.label, colour: $0.colour) })
            let top = try #require(report.mesh.faces.first { $0.body == 1 })
            #expect(try await engine.describeFace(FacePick(face: top.index)).body == "left eye")

            let sliced = try await engine.slice(SliceRequest()), slice = sliced.summary
            #expect(FileManager.default.fileExists(atPath: sliced.file.path))
            #expect(slice.seconds == 780.5 && slice.layers == 64)
            #expect(slice.grams == 4.12 && abs(slice.metres - 2 * 0.67848) < 1e-9)
            #expect(slice.bodies == bodies && slice.filamentChanges == 2 && slice.wastedGrams == 1 && slice.changeSeconds == 200)
            #expect(slice.filaments.map(\.colour) == ["#FFFFFF", "#0000FF"])
            #expect(slice.copies == 1)
            // The reader runs in the sandbox too, over a file that is not in the design's folder.
            let elsewhere = try Fixtures.temporaryFolder("print-files"), kept = elsewhere.appending(component: "kept.gcode.3mf")
            defer { try? FileManager.default.removeItem(at: elsewhere) }
            try FileManager.default.copyItem(at: sliced.file, to: kept)
            let print = try await engine.layers(of: kept)
            #expect(print.layers.map(\.z) == [0.2, 0.4] && print.lineCount == 2 && print.object.high.x > 140)
            #expect(settings.made(slice) && PrinterSettings(toml: toml)?.made(slice) == false)

            let placement = try await engine.place(copies: 3, size: report.size, filaments: 2)
            #expect(placement == CopyPlacement(fits: placement.fits, offsets: [[0, 0], [0, 26], [0, 52]]) && placement.fits > 30)
            #expect(try await engine.slice(SliceRequest(copies: 3)).summary.copies == 3)

            // Another design on the same bed, kept as the app keeps it: in a filament of its own, and in one it shares.
            let keptLid = try Fixtures.temporaryFolder("kept")
            defer { try? FileManager.default.removeItem(at: keptLid) }
            try FileManager.default.copyItem(at: report.stl, to: keptLid.appending(component: AddedDesign.Kept.stl))
            func keep(colour: String) throws {
                try Data(#"{"name": "Lid", "filament": "Bambu PLA Basic", "colour": "\#(colour)", "bodies": []}"#.utf8).write(to: keptLid.appending(component: AddedDesign.Kept.piece))
            }
            let lid = PlacedWith(name: "Lid", size: report.size, copies: 2, filaments: [ProjectFilament(slot: 1, name: "Bambu PLA Basic", colour: "#00AA00")])
            let bed = try await engine.place("Block", copies: 1, size: report.size, filaments: report.filaments, with: [lid])
            #expect(bed.problem == nil && bed.own == CopyPlacement(fits: 1, offsets: [[0, 0]]))
            #expect(bed.others.map(\.fits) == [2] && bed.others[0].offsets.allSatisfy { abs($0.x) >= 20 || abs($0.y) >= 20 }, "\(bed)")
            try keep(colour: "#00AA00")
            let together = try await engine.slice(SliceRequest(others: [SlicedWith(folder: keptLid, copies: 2)], title: "Block")).summary
            #expect(together.others == [PrintedOther(name: "Lid", copies: 2)] && together.copies == 1)
            #expect(together.filaments.map(\.colour) == ["#FFFFFF", "#0000FF", "#00AA00"])
            try keep(colour: "#FFFFFF")
            #expect(try await engine.slice(SliceRequest(others: [SlicedWith(folder: keptLid, copies: 1)])).summary.filaments.count == 2, "white is loaded once")

            let many = PlacedWith(name: "Lid", size: [200, 200, 5], copies: 3, filaments: lid.filaments)
            #expect(try await engine.place("Block", copies: 1, size: report.size, filaments: report.filaments, with: [many]).problem?.contains("“Lid”") == true)
        }
    }

    /// The same as `splitsAnObjectAndSlicesOneBedOfIt`, with the toolkit, inside the sandbox.
    @Test(.enabled(if: Toolkit.canSlice, "needs threedpo.worker and Bambu Studio"))
    func splitsAnObjectThatIsTooBig() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        try await Toolkit.withEngine(configure: { $0.bambuStudio = slicer.app }) { engine in
            try "from build123d import *\npart = Pos(0, 0, 10) * Box(400, 60, 20)\n".write(to: engine.design.script, atomically: true, encoding: .utf8)
            guard case .built(let report) = try await engine.fullBuild(BuildOptions()) else { return #expect(Bool(false), "it did not build") }
            #expect(report.checks.failOnlyOnSize, "\(report.checks)")
            let made = try await engine.split(cuts: nil, pegs: .normal)
            #expect(made.cuts == [SplitCut(.x, at: 0)] && made.pieces.map(\.name) == ["left", "right"] && made.problem == nil)
            #expect(made.joints.map(\.pegs.count) == [2] && !made.pieces.contains { $0.checks.contains { $0.status == .fail } })
            #expect(made.pieces.allSatisfy { abs(Double($0.mesh.boundsMax.x - $0.mesh.boundsMin.x) - $0.size[0]) < 0.1 && abs($0.mesh.boundsMin.z) < 0.01 })
            #expect(abs(made.bands[0].boundsMin.x + made.bands[0].boundsMax.x) < 0.01, "where the cut is")
            for bed in 1...made.beds {
                let file = try await engine.slice(SliceRequest(source: .bed(bed))).file
                #expect(file.lastPathComponent == "\(engine.design.name)-bed-\(bed).gcode.3mf" && FileManager.default.fileExists(atPath: file.path))
            }
            await #expect(throws: EngineError.self) { try await engine.split(cuts: [SplitCut(.x, at: 500)], pegs: .normal) }
        }
    }

    /// The same as `makesAFitTestPieceAndSlicesIt`, with the toolkit, inside the sandbox.
    @Test(.enabled(if: Toolkit.canSlice, "needs threedpo.worker and Bambu Studio"))
    func makesAndSlicesAFitTestPieceBesideTheDesign() async throws {
        let slicer = try StandInSlicer(toolkit: Toolkit.repository, configuration: Toolkit.configuration)
        defer { slicer.remove() }
        try await Toolkit.withEngine(configure: { $0.bambuStudio = slicer.app }) { engine in
            let code = """
                from build123d import *
                DEPTH = 8
                PEG_CLEARANCE = 0.2  # mm on each side
                EXPECT = {"size": (20, 20, DEPTH)}
                part = Pos(0, 0, DEPTH / 2) * (Box(20, 20, DEPTH) - Cylinder(5 + PEG_CLEARANCE, DEPTH))

                """
            try code.write(to: engine.design.script, atomically: true, encoding: .utf8)
            await #expect(throws: EngineError.self, "it has no script yet") { try await engine.fitTest(around: nil) }
            try """
                from build123d import Cylinder, Pos
                from threedpo import fittest
                CLEARANCE = "PEG_CLEARANCE"
                HOW = "Push the peg into each hole."

                def piece(clearance):
                    return fittest.design(DEPTH=5, PEG_CLEARANCE=clearance).part

                def mate():
                    return Pos(0, 0, 5) * Cylinder(5, 10)
                """.write(to: engine.design.folder.appending(component: FitTest.script), atomically: true, encoding: .utf8)
            let made = try await engine.fitTest(around: nil)
            #expect(made.parameter == "PEG_CLEARANCE" && made.how == "Push the peg into each hole.")
            #expect(made.clearances == [0.1, 0.15, 0.2, 0.25, 0.3])
            #expect(!made.checks.isEmpty && !made.checks.contains { $0.status == .fail }, "\(made.checks)")
            #expect(FileManager.default.fileExists(atPath: try #require(made.preview).path))
            let sliced = try await engine.slice(SliceRequest(source: .fitTest))
            #expect(sliced.file.lastPathComponent == "\(engine.design.name)-fit-test.gcode.3mf")
            #expect(FileManager.default.fileExists(atPath: sliced.file.path))
            #expect(!FileManager.default.fileExists(atPath: engine.design.outputFolder.appending(component: "part.stl").path))
            #expect(try String(contentsOf: engine.design.script, encoding: .utf8) == code)
        }
    }

    @Test(.enabled(if: Toolkit.hasWorker, "the repository has no Python environment: run `uv sync`"))
    func importsAndChangesAMesh() async throws {
        try await Toolkit.withEngine { engine in
            let elsewhere = try Fixtures.temporaryFolder("downloads")
            defer { try? FileManager.default.removeItem(at: elsewhere) }
            let file = elsewhere.appending(component: "box.stl")
            try Self.stl(of: MeshFixtures.plainBox(size: [30, 20, 10])).write(to: file)
            let imported = try await engine.importMesh(from: file)
            #expect(abs(imported.volume - 6000) < 1)
            let measured = try await engine.meshOperation(.measure)
            #expect(abs(try #require(measured.measurement).flatBottomArea - 600) < 1)
            for operation in [MeshOperation.scale(.longestSide(60)), .addBase(thickness: 2, margin: 0)] {
                #expect(try await engine.meshOperation(operation).changedDesign)
            }
            guard case .built(let report) = try await engine.fullBuild(BuildOptions()) else {
                Issue.record("the changed mesh did not build")
                return
            }
            #expect(abs(report.size[0] - 60) < 0.01)
            #expect(!report.mesh.isCAD)

            // It is 60 x 40 mm on a 2 mm base, and has no faces: a pin on it is a place in its bounding box.
            let spot = try #require(try await engine.describeSpot(FacePick(face: 0, point: [10, 5, report.size[2]], normal: [0, 0, 1])))
            #expect(spot.signature == FaceSignature(type: "point", vector: [10, 5, report.size[2]]))
            #expect(spot.description.contains("40.00 mm from the left and 20.00 mm from the right, 25.00 mm from the front and 15.00 mm from the back"))
        }
    }

    @Test(.enabled(if: Toolkit.hasWorker, "the repository has no Python environment: run `uv sync`"))
    func tracesAnAttachedPictureThatTheDesignThenReads() async throws {
        try await Toolkit.withEngine { engine in
            let attachments = engine.design.workingFolder.appending(component: "attachments")
            try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
            try Self.bmp(width: 40, height: 20, dark: { x, y in (10..<30).contains(x) && (5..<15).contains(y) })
                .write(to: attachments.appending(component: "Badge.bmp"))
            let traced = try await engine.trace(TraceRequest(picture: "./attachments/Badge.bmp", size: .width(30)))
            #expect(traced.file == "badge.outline.json")
            #expect(traced.summary.hasPrefix("Traced the dark parts of Badge.bmp: 1 piece with 0 holes, 30.00 x 15.0"))
            try Data("""
                from build123d import *
                from threedpo import outlines

                logo = outlines.load("badge.outline.json")
                part = extrude(logo.faces()[0], amount=2)

                """.utf8).write(to: engine.design.script)
            guard case .built(let report) = try await engine.fullBuild(BuildOptions()) else {
                Issue.record("the design that reads the outline did not build")
                return
            }
            #expect(abs(report.size[0] - 30) < 0.01)
            try Data(#"<svg xmlns="http://www.w3.org/2000/svg"><circle r="5"/><rect x="-1" y="-1" width="2" height="2" fill="white"/></svg>"#.utf8)
                .write(to: attachments.appending(component: "Ring.svg"))
            let drawing = try await engine.trace(TraceRequest(picture: "./attachments/Ring.svg", size: .width(30)))
            #expect(drawing.file == "ring.outline.json")
            #expect(drawing.summary.hasPrefix("Traced the shapes of Ring.svg: 1 piece with 1 hole, 30.00 x 30.00 mm"))
            await #expect(throws: EngineError.self) { try await engine.trace(TraceRequest(picture: "../elsewhere.png", size: .width(30))) }
        }
    }

    /// An uncompressed 24-bit BMP, black where `dark` says and white elsewhere.
    private static func bmp(width: Int, height: Int, dark: (Int, Int) -> Bool) -> Data {
        let row = (width * 3 + 3) / 4 * 4
        var data = Data("BM".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(UInt32(54 + row * height)); append(UInt32(0)); append(UInt32(54))
        append(UInt32(40)); append(Int32(width)); append(Int32(-height)); append(UInt16(1)); append(UInt16(24))
        append(UInt32(0)); append(UInt32(row * height)); append(Int32(2835)); append(Int32(2835)); append(UInt32(0)); append(UInt32(0))
        for y in 0..<height {
            for x in 0..<width { data.append(contentsOf: [UInt8](repeating: dark(x, y) ? 0 : 255, count: 3)) }
            data.append(contentsOf: [UInt8](repeating: 0, count: row - width * 3))
        }
        return data
    }

    /// Binary STL: an 80-byte header, a count, then 50 bytes a triangle.
    private static func stl(of mesh: ViewportMesh) -> Data {
        var data = Data(count: 80)
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        append(UInt32(mesh.triangleCount))
        let (positions, indices) = (mesh.positions, mesh.indices)
        for corner in indices.indices {
            if corner % 3 == 0 { for _ in 0..<3 { append(Float(0)) } }
            let point = positions[Int(indices[corner])]
            append(point.x)
            append(point.y)
            append(point.z)
            if corner % 3 == 2 { append(UInt16(0)) }
        }
        return data
    }
}
