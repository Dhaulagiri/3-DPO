import Core
@testable import EngineBridge
import Foundation
import TestSupport
import Testing

@Suite struct WorkerEngineTests {
    /// Runs a test with an engine over a fake worker and leaves no process or folder behind.
    func withEngine(
        ready: String? = nil, configure: (inout EngineConfiguration) -> Void = { _ in },
        _ test: (WorkerEngine, FakeWorker) async throws -> Void
    ) async throws {
        let fake = try ready.map { try FakeWorker(ready: $0) } ?? FakeWorker()
        var configuration = fake.configuration
        configure(&configuration)
        let engine = WorkerEngine(design: fake.design, configuration: configuration, builderRole: .standIn)
        let result: Result<Void, any Error>
        do { result = .success(try await test(engine, fake)) } catch { result = .failure(error) }
        await engine.shutdown()
        fake.remove()
        try result.get()
    }

    /// The engine works: it answers a request that needs nothing built.
    func expectAnswer(from engine: WorkerEngine) async throws {
        let text = try await engine.help(for: "Box")
        #expect(text == "Help on Box")
    }

    // MARK: every operation

    @Test func rebuildsLive() async throws {
        try await withEngine { engine, fake in
            guard case .built(let live) = try await engine.liveRebuild(overrides: ["WALL": .number(3), "LID": .flag(false), "OFFSET": .tuple([1, 2.5])]) else {
                Issue.record("it did not build")
                return
            }
            #expect(live.size == [40, 20, 10])
            #expect(live.seconds == 0.02)
            #expect(live.mesh == MeshFixtures.box(size: [40, 20, 10]))
            #expect(live.bodies == Self.bodies && live.filaments == Self.filaments && live.colourCost == Self.cost)
            let request = try #require(try fake.requests("live").first)
            #expect(request["overrides"] == ["WALL": 3, "LID": false, "OFFSET": [1, 2.5]])
            #expect(request["design"]?.stringValue == fake.design.script.path)
            #expect(request["cwd"]?.stringValue.map { URL(filePath: $0).lastPathComponent } == "work")
            let mesh = try #require(request["mesh_out"]?.stringValue)
            #expect(!mesh.hasPrefix(fake.design.workingFolder.path))
            #expect(!FileManager.default.fileExists(atPath: mesh), "the mesh file was left behind")
        }
    }

    static let bodies = [
        DesignBody(label: "block", colour: "#FFFFFF", designColour: "#FFFFFF", slot: 1),
        DesignBody(label: "left eye", colour: "#00FF00", designColour: nil, slot: 2),
    ]
    static let cost = ColourCost(
        changes: 4, minutes: 6, grams: 2, main: "block",
        bodies: [.init(label: "block", layers: 25, low: 0, high: 5, changes: 0), .init(label: "left eye", layers: 4, low: 4.2, high: 5, changes: 4)],
        shared: .init(labels: ["left eye", "right eye"], changes: 4))
    static let filaments = [ProjectFilament(slot: 1, name: "PLA", colour: "#FFFFFF"), ProjectFilament(slot: 2, name: "PLA", colour: "#00FF00")]

    @Test func buildsInFull() async throws {
        try await withEngine { engine, fake in
            guard case .built(let report) = try await engine.fullBuild(BuildOptions(renderPreview: true, tweaked: true)) else {
                Issue.record("it did not build")
                return
            }
            #expect(report.volume == 8000)
            #expect(report.checks.map(\.status) == [.stale])
            #expect(report.mesh.faces.count == 6)
            #expect(report.stl.path == fake.design.outputFolder.appending(component: "part.stl").path)
            #expect(report.step?.lastPathComponent == "part.step")
            #expect(report.preview?.lastPathComponent == "preview.png")
            #expect(report.parameterEffects == [ParameterEffect(parameter: "WALL", faces: [4, 5])])
            #expect(report.bodies == Self.bodies && report.filaments == Self.filaments && report.colourCost == Self.cost)
            #expect(report.faces == Array(repeating: NamedFace(label: "Flat face facing -X", place: "area 200.0 mm2"), count: 6))
            _ = try await engine.fullBuild(BuildOptions(designersProject: URL(filePath: "/work/model.3mf")))
            let builds = try fake.requests("full")
            #expect(builds[0]["project"] == nil && builds[1]["project"] == "/work/model.3mf")
        }
    }

    @Test func readsAndWritesParameters() async throws {
        try await withEngine { engine, fake in
            let list = try await engine.parameters()
            #expect(!list.expectationFollowsParameters)
            #expect(list.parameters.map(\.name) == ["WALL", "LABEL", "LID", "OFFSET"], "derived and internal values are not offered")
            #expect(list.parameters[0] == Parameter(name: "WALL", value: .number(2), unit: "mm", range: 1.2...4, hint: "1.2..4", group: "Walls", line: 1))
            #expect(list.parameters.map(\.value) == [.number(2), .text("M4"), .flag(true), .tuple([1, 2.5])])
            try await engine.apply(overrides: ["LABEL": .text("M5")])
            #expect(try fake.requests("apply").first?["overrides"] == ["LABEL": "M5"])
        }
    }

    @Test func splitsAnObjectAndSlicesOneBedOfIt() async throws {
        try await withEngine { engine, fake in
            let made = try await engine.split(cuts: nil, pegs: .normal)
            #expect(made.cuts == [SplitCut(.x, at: 0)] && made.low == [-20, -10, 0] && made.high == [20, 10, 10] && made.beds == 2)
            #expect(made.pieces.map(\.name) == ["left", "right"] && made.pieces.map(\.bed) == [1, 2] && made.pieces[0].colours.count == 2)
            #expect(made.problem == nil && made.notes == ["Mind the paint."] && made.bands.count == 1 && made.clearance == 0.15)
            let bed = try #require(made.standing(onBed: 1))
            #expect(bed.others == [StandingMesh(mesh: made.pegs[0].mesh, offsets: [[-40, 0], [-40, 20]], colours: [nil])], "from the middle of the piece")
            #expect(made.pegCount(onBed: 1) == 2 && made.pegCount(onBed: 2) == 0 && made.standing(onBed: 3) == nil)
            _ = try await engine.split(cuts: [SplitCut(.x, at: 3.5)], pegs: .normal)
            let requests = try fake.requests("split")
            #expect(requests[0]["cuts"] == nil && requests[0]["fit"] == "normal" && requests[1]["cuts"] == [["axis": "x", "at": 3.5]])
            #expect(try await engine.split(cuts: [SplitCut(.x, at: 4.5)], pegs: .normal).beds == 25, "the most pieces, each on a bed, and one of pegs")

            await #expect(throws: EngineError.requestFailed(message: "SliceError: Cut 1 is within 5 mm of the end of the object.")) { try await engine.split(cuts: nil, pegs: .loose) }
            await #expect(throws: EngineError.invalidReply("split: the pieces are not what the protocol says")) { try await engine.split(cuts: nil, pegs: .tight) }

            _ = try await engine.slice(SliceRequest(source: .bed(2)))
            #expect(try fake.requests("slice").last?["bed"] == 2)
        }
    }

    @Test func makesAFitTestPieceAndSlicesIt() async throws {
        try await withEngine { engine, fake in
            let made = try await engine.fitTest(around: 0.2)
            #expect(made.parameter == "LID_CLEARANCE" && made.clearances == [0.1, 0.15, 0.2, 0.25, 0.3] && made.how == "Try it.")
            #expect(made.size == [92, 40, 6] && made.mesh.faces.count == 6 && made.checks.map(\.status) == [.ok])
            #expect(made.preview?.path == fake.design.outputFolder.appending(components: "fit-test", "preview.png").path, "never where the reply says")
            _ = try await engine.fitTest(around: nil)
            let requests = try fake.requests("fit_test")
            #expect(requests[0]["around"] == 0.2 && requests[0]["name"] == "tray" && requests[1]["around"] == nil)
            await #expect(throws: EngineError.requestFailed(message: "DesignError: fit_test.py, line 3: no")) { try await engine.fitTest(around: 9) }

            _ = try await engine.slice(SliceRequest(source: .fitTest))
            _ = try await engine.slice(SliceRequest())
            let slices = try fake.requests("slice")
            #expect(slices[0]["fit_test"] == true && slices[1]["fit_test"] == nil)
        }
    }

    @Test func describesAndFindsFaces() async throws {
        try await withEngine { engine, fake in
            await #expect(throws: EngineError.requestFailed(message: "Nothing has been built yet.")) {
                try await engine.describeFace(FacePick(face: 5))
            }
            _ = try await engine.liveRebuild(overrides: [:])
            let face = try await engine.describeFace(FacePick(face: 5, point: [1, 2, 10], normal: [0, 0, 1]))
            #expect(face == FaceReference(label: "Flat face facing +Z", description: "A flat face.", signature: FaceSignature(type: "plane", vector: [0, 0, 10]), body: "left eye"))
            #expect(try fake.requests("describe").first?["point"] == [1, 2, 10])
            #expect(try fake.requests("describe").first?["spot"] == nil)
            #expect(try await engine.resolve(face.signature) == 5)
            #expect(try await engine.resolve(FaceSignature(type: "torus", vector: [1])) == nil)
        }
    }

    @Test func describesASpotOrSaysThatItIsNotOnTheFace() async throws {
        try await withEngine { engine, fake in
            _ = try await engine.liveRebuild(overrides: [:])
            let spot = try await engine.describeSpot(FacePick(face: 5, point: [1, 2, 10], normal: [0, 0, 1]))
            #expect(spot == SpotReference(label: "Flat face facing +Z", description: "- a spot", point: [1, 2, 10], normal: [0, 0, 1],
                                          signature: FaceSignature(type: "plane", vector: [0, 0, 10])))
            #expect(try fake.requests("describe").first?["spot"] == true)
            #expect(try await engine.describeSpot(FacePick(face: 5, point: [1, 2, 14])) == nil)
        }
    }

    @Test func importsAndChangesMeshes() async throws {
        try await withEngine { engine, fake in
            let elsewhere = fake.folder.appending(component: "Downloads")
            try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            for name in ["knob.3mf", "broken.stl"] { try Data(name.utf8).write(to: elsewhere.appending(component: name)) }
            let imported = try await engine.importMesh(from: elsewhere.appending(component: "knob.3mf"))
            let copy = try #require(try fake.requests("import_mesh").first?["source"]?.stringValue)
            #expect(copy.hasSuffix("/knob.3mf") && !copy.hasPrefix(elsewhere.path))
            #expect(!FileManager.default.fileExists(atPath: copy), "the copy was left behind")
            #expect(imported.volume == 6000)
            #expect(imported.repair == MeshRepair(volumeChangePercent: 0.2, accepted: true))
            #expect(imported.scaledToFitPercent == 64.5)
            #expect(imported.attribution == SourceAttribution(title: "A knob", designer: "Someone", licence: "BY", fileIDs: SourceFileIDs(designModelID: "12")))
            #expect(imported.descriptionText == "Turns.")
            #expect(imported.project?.filaments == [ProjectFilament(slot: 1, name: "PLA", colour: "#FF0000")])
            #expect(imported.project?.layerCommands == 3)
            await #expect(throws: EngineError.requestFailed(message: "the repair changed the volume by 90%")) {
                try await engine.importMesh(from: elsewhere.appending(component: "broken.stl"))
            }
            await #expect(throws: EngineError.self) { try await engine.importMesh(from: elsewhere.appending(component: "none.stl")) }

            let measured = try await engine.meshOperation(.measure)
            #expect(measured.summary == "Measured the part: 30 x 20.46 x 10 mm.")
            #expect(!measured.changedDesign)
            #expect(measured.measurement?.openings == [CircularOpening(axis: "z", centre: [0, 0, 5], diameter: 6.1)])
            for operation in [MeshOperation.scale(.factor(1.5)), .scale(.longestSide(50)), .scale(.side(.z, 40)), .addBase(thickness: 2, margin: 1), .fitTo(opening: 0, clearance: 0.3)] {
                #expect(try await engine.meshOperation(operation).changedDesign)
            }
            let scales = try fake.requests("scale")
            #expect(scales[0]["factor"] == 1.5 && scales[0]["longest_mm"] == nil)
            #expect(scales[1]["longest_mm"] == 50 && scales[1]["factor"] == nil)
            #expect(scales[2]["side"] == "z" && scales[2]["length_mm"] == 40 && scales[2]["factor"] == nil)
            #expect(try fake.requests("add_base").first?["margin"] == 1)
            #expect(try fake.requests("fit_to").first?["clearance"] == 0.3)
        }
    }

    @Test func aMeasuredSizeIsWrittenTheToolkitsWayWhateverTheLocale() async {
        // In a process of its own, because the locale is the whole process's.
        await #expect(processExitsWith: .success) {
            UserDefaults.standard.setVolatileDomain(["AppleLocale": "de_DE"], forName: UserDefaults.argumentDomain)
            try #require(12.5.formatted() == "12,5")
            let reply = MeasureReply(size: [12.5, 1060, 25.456], volume_mm3: 1, triangles: 12, bodies: 1, flat_bottom_area_mm2: 1, openings: [])
            #expect(reply.result.summary == "Measured the part: 12.5 x 1060 x 25.46 mm.")
        }
    }

    @Test func slicesInAWorkerOfItsOwn() async throws {
        try await withEngine { engine, fake in
            _ = try await engine.fullBuild(BuildOptions())
            let sliced = try await engine.slice(SliceRequest())
            #expect(sliced.summary.seconds == 780)
            #expect(sliced.summary.supports == .tree)
            #expect(sliced.summary.presets == SlicePresets(machine: "P2S", process: "0.20mm", plate: "Textured PEI Plate"))
            #expect(sliced.summary.filaments == [FilamentUsage(slot: 1, name: "PLA", grams: 2.1, metres: 0.68, wastedGrams: 0.4)])
            #expect(sliced.summary.filamentChanges == 6 && sliced.summary.wastedGrams == 0.4 && sliced.summary.changeSeconds == 550.5 && sliced.summary.bodies == Self.bodies)
            #expect(sliced.file.lastPathComponent == "tray.gcode.3mf")
            _ = try await engine.slice(SliceRequest(source: .project(URL(filePath: "/work/model.3mf")), plate: 2, filamentForSlot: [1: "Bambu PLA Basic"], colourForSlot: [2: "#2F5FD0"]))
            let slices = try fake.requests("slice")
            #expect(slices[0]["project"] == nil && slices[0]["plate"] == nil)
            #expect(slices[1]["project"] == "/work/model.3mf" && slices[1]["plate"] == 2)
            #expect(slices[1]["filaments"] == ["1": "Bambu PLA Basic"] && slices[1]["colours"] == ["2": "#2F5FD0"])
            let builds = try fake.requests("full")
            #expect(slices[0]["pid"] != builds[0]["pid"])
        }
    }

    // MARK: designs that do not build

    @Test func aValueThatDoesNotBuildIsAResultAndTheNextRequestWorks() async throws {
        try await withEngine { engine, fake in
            guard case .doesNotBuild(let failure) = try await engine.liveRebuild(overrides: ["WALL": .number(40)]) else {
                Issue.record("it built")
                return
            }
            #expect(failure == BuildFailure(message: "ValueError: WALL = 40 leaves no solid", trace: "Traceback: part.py, line 1"))
            guard case .built = try await engine.liveRebuild(overrides: ["WALL": .number(3)]) else {
                Issue.record("the next value did not build")
                return
            }
            try "MODE=raise".write(to: fake.design.script, atomically: true, encoding: .utf8)
            guard case .failed = try await engine.fullBuild(BuildOptions()) else {
                Issue.record("it built")
                return
            }
        }
    }

    @Test func aDesignThatNeverFinishesIsStopped() async throws {
        try await withEngine(configure: { $0.timeLimits.live = .seconds(2) }) { engine, fake in
            guard case .doesNotBuild(let failure) = try await engine.liveRebuild(overrides: ["MODE": .text("hang")]) else {
                Issue.record("it built")
                return
            }
            #expect(failure.message.contains("did not finish"))
            // what the worker had started is stopped with it
            let child = try #require(pid_t(try String(contentsOf: fake.folder.appending(component: "child.pid"), encoding: .utf8)))
            #expect(try await eventually { !isRunning(child) })
            guard case .built = try await engine.liveRebuild(overrides: [:]) else {
                Issue.record("the next request did not work")
                return
            }
        }
    }

    /// What does not fit in the pipe waits to be written for as long as the worker does not read.
    @Test(.timeLimit(.minutes(1))) func aWorkerThatNeverReadsItsRequestIsStopped() async throws {
        let deaf = "import time; print('{\"ready\": true, \"protocol\": 1}', flush=True); time.sleep(20)"
        try await withEngine(configure: {
            $0.workerArguments = ["-c", deaf]
            $0.timeLimits.live = .seconds(1)
        }) { engine, _ in
            let started = ContinuousClock.now
            guard case .doesNotBuild(let failure) = try await engine.liveRebuild(overrides: ["LABEL": .text(String(repeating: "a", count: 1 << 20))]) else {
                Issue.record("it built")
                return
            }
            #expect(failure.message.contains("did not finish"))
            #expect(ContinuousClock.now - started < .seconds(10))
        }
    }

    // MARK: workers that die

    @Test func aWorkerThatCrashesIsAnErrorAndTheNextRequestWorks() async throws {
        try await withEngine { engine, fake in
            await #expect(throws: EngineError.workerStopped(detail: "Segmentation fault: 11")) {
                try await engine.liveRebuild(overrides: ["MODE": .text("die")])
            }
            try await expectAnswer(from: engine)
            let (crashed, answered) = (try fake.requests("live"), try fake.requests("help"))
            #expect(answered[0]["pid"] != crashed[0]["pid"])
        }
    }

    @Test func aWorkerThatDiesWhileAnsweringIsReportedAsStopped() async throws {
        try await withEngine { engine, _ in
            await #expect(throws: EngineError.workerStopped(detail: "Segmentation fault: 11")) {
                try await engine.liveRebuild(overrides: ["MODE": .text("die mid-answer")])
            }
            try await expectAnswer(from: engine)
        }
    }

    @Test func aLastAnswerCountsWithoutALineBreak() async throws {
        try await withEngine { engine, _ in
            guard case .built = try await engine.liveRebuild(overrides: ["MODE": .text("end without a line break")]) else {
                Issue.record("it did not build")
                return
            }
            #expect(try await eventually { await engine.builder.processID == nil })
            try await expectAnswer(from: engine)
        }
    }

    @Test func killingTheWorkerMidRequestIsAnErrorAndTheNextRequestWorks() async throws {
        try await withEngine { engine, fake in
            try await engine.warmUp()
            let worker = try #require(await engine.builder.processID)
            async let hanging = engine.liveRebuild(overrides: ["MODE": .text("hang")])
            #expect(try await eventually { FileManager.default.fileExists(atPath: fake.folder.appending(component: "child.pid").path) })
            kill(worker, SIGKILL)
            do {
                _ = try await hanging
                Issue.record("it was answered")
            } catch let error as EngineError {
                guard case .workerStopped = error else { throw error }
            }
            guard case .built = try await engine.liveRebuild(overrides: [:]) else {
                Issue.record("the next request did not work")
                return
            }
        }
    }

    @Test func aWorkerThatDiesWhileIdleIsReplacedUnnoticed() async throws {
        try await withEngine { engine, _ in
            try await engine.warmUp()
            let worker = try #require(await engine.builder.processID)
            kill(worker, SIGKILL)
            #expect(try await eventually { await engine.builder.processID == nil })
            try await expectAnswer(from: engine)
            #expect(await engine.builder.processID != worker)
        }
    }

    @Test func aNewWorkerRebuildsWhatASelectionRefersTo() async throws {
        try await withEngine { engine, fake in
            _ = try await engine.liveRebuild(overrides: ["WALL": .number(3)])
            await #expect(throws: EngineError.self) { try await engine.liveRebuild(overrides: ["MODE": .text("die")]) }
            #expect(try await engine.describeFace(FacePick(face: 5)).label == "Flat face facing +Z")
            #expect(try fake.requests("live").last?["overrides"] == ["WALL": 3])

            // with other code it would be a different part
            await #expect(throws: EngineError.self) { try await engine.liveRebuild(overrides: ["MODE": .text("die")]) }
            try "WALL = 5\n".write(to: fake.design.script, atomically: true, encoding: .utf8)
            await #expect(throws: EngineError.requestFailed(message: "The code has changed since the part was built. Build it again first.")) {
                try await engine.describeFace(FacePick(face: 5))
            }
        }
    }

    @Test func anAnswerThatIsNotJSONIsAnErrorAndTheNextRequestWorks() async throws {
        try await withEngine { engine, _ in
            do {
                _ = try await engine.liveRebuild(overrides: ["MODE": .text("babble")])
                Issue.record("it was accepted")
            } catch let error as EngineError {
                guard case .invalidReply = error else { throw error }
            }
            try await expectAnswer(from: engine)
        }
    }

    // MARK: starting and stopping

    @Test func refusesAnUnknownProtocolVersion() async throws {
        try await withEngine(ready: #"{"ready": true, "import_seconds": 0, "protocol": 2}"#) { engine, _ in
            await #expect(throws: EngineError.invalidReply("the toolkit speaks version 2 of the worker protocol and this app speaks version 1")) {
                try await engine.warmUp()
            }
        }
    }

    @Test func saysWhenPythonIsMissing() async throws {
        try await withEngine(configure: { $0.python = URL(filePath: "/nowhere/bin/python") }) { engine, _ in
            await #expect(throws: EngineError.missing(.python, lookedIn: "/nowhere/bin/python")) { try await engine.warmUp() }
        }
    }

    @Test func saysWhenTheWorkerCannotStart() async throws {
        try await withEngine(configure: { $0.workerArguments = ["-m", "no_such_module"] }) { engine, _ in
            do {
                try await engine.warmUp()
                Issue.record("it started")
            } catch let EngineError.workerStopped(detail) {
                #expect(detail.contains("no_such_module"))
            }
        }
    }

    @Test func shutsDownBothWorkers() async throws {
        try await withEngine { engine, fake in
            try await engine.warmUp()
            let workers = [try #require(await engine.builder.processID), try #require(await engine.slicer.processID)]
            #expect(workers.allSatisfy(isRunning))
            await engine.shutdown()
            #expect(!workers.contains(where: isRunning))
            #expect(try fake.requests("quit").count == 2)
            await #expect(throws: EngineError.workerStopped(detail: "The design was closed.")) { try await engine.help(for: "Box") }
        }
    }

    @Test func anEngineThatIsForgottenStopsItsWorkers() async throws {
        let fake = try FakeWorker()
        defer { fake.remove() }
        var engine: WorkerEngine? = WorkerEngine(design: fake.design, configuration: fake.configuration, builderRole: .standIn)
        try await engine?.warmUp()
        let worker = try #require(await engine?.builder.processID)
        engine = nil
        #expect(try await eventually { !isRunning(worker) })
    }

    // MARK: layers

    private func printFile(_ fake: FakeWorker, _ says: String) throws -> URL {
        let file = fake.folder.appending(component: "tray.gcode.3mf")
        try Data(says.utf8).write(to: file)
        return file
    }

    @Test func readsLayersInAProcessOfItsOwnThatEnds() async throws {
        try await withEngine { engine, fake in
            let print = try await engine.layers(of: printFile(fake, "sliced"))
            #expect(print.layers.count == 5)
            let request = try #require(try fake.requests("layers").first), read = try #require(request["file"]?.stringValue)
            #expect(URL(filePath: read).lastPathComponent == "tray.gcode.3mf" && !read.hasPrefix(fake.folder.path), "a copy, which the sandbox lets it read")
            #expect(!FileManager.default.fileExists(atPath: URL(filePath: read).deletingLastPathComponent().path))
            let reader = pid_t(try #require(request["pid"]?.intValue))
            #expect(try await eventually { !isRunning(reader) })
        }
    }

    @Test func layersThatCannotBeReadSayWhy() async throws {
        try await withEngine { engine, fake in
            await #expect(throws: EngineError.requestFailed(message: "The sliced file has no layers in it.")) { try await engine.layers(of: printFile(fake, "empty")) }
            await #expect(throws: EngineError.invalidReply("the layers could not be read: notLayers")) { try await engine.layers(of: printFile(fake, "nonsense")) }
            await #expect(throws: EngineError.workerStopped(detail: "Segmentation fault: 11")) { try await engine.layers(of: printFile(fake, "die")) }
            await #expect(throws: EngineError.self) { try await engine.layers(of: fake.folder.appending(component: "none.3mf")) }
        }
        try await withEngine(configure: { $0.timeLimits.layers = .milliseconds(400) }) { engine, fake in
            await #expect(throws: EngineError.requestFailed(message: "The layers could not be read within 400 milliseconds.")) {
                try await engine.layers(of: printFile(fake, "hang"))
            }
        }
    }

    @Test func layersNoLongerWantedAreNotRead() async throws {
        try await withEngine { engine, fake in
            let file = try printFile(fake, "hang")
            let reading = Task { try await engine.layers(of: file) }
            #expect(try await eventually { FileManager.default.fileExists(atPath: fake.folder.appending(component: "child.pid").path) })
            let reader = pid_t(try #require(try fake.requests("layers").first?["pid"]?.intValue))
            // Nothing else waits for it.
            try await expectAnswer(from: engine)
            reading.cancel()
            await #expect(throws: CancellationError.self) { try await reading.value }
            #expect(try await eventually { !isRunning(reader) })
        }
    }

    // MARK: slices

    @Test func liveRebuildsWorkDuringASliceAndCancellingItStopsTheSlicer() async throws {
        try await withEngine { engine, fake in
            let slice = Task { try await engine.slice(SliceRequest(source: .project(URL(filePath: "/work/model.3mf")), plate: 8)) }
            #expect(try await eventually { FileManager.default.fileExists(atPath: fake.folder.appending(component: "child.pid").path) })
            guard case .built = try await engine.liveRebuild(overrides: [:]) else {
                Issue.record("it did not build")
                return
            }
            let slicer = try #require(await engine.slicer.processID)
            slice.cancel()
            await #expect(throws: CancellationError.self) { try await slice.value }
            #expect(try await eventually { !isRunning(slicer) })
            _ = try await engine.slice(SliceRequest())
        }
    }

    @Test func aFailedSliceSaysWhyAndAMissingSlicerIsNamed() async throws {
        let failing = SliceRequest(source: .project(URL(filePath: "/work/model.3mf")), plate: 9)
        let studio = try FakeApp(executable: "BambuStudio")
        defer { studio.remove() }
        try await withEngine(configure: { $0.bambuStudio = studio.url }) { engine, _ in
            await #expect(throws: EngineError.sliceFailed(message: "T65535: the slicer was probably run inside a sandbox")) {
                try await engine.slice(failing)
            }
        }
        try await withEngine { engine, fake in
            let missing = EngineError.missing(.bambuStudio, lookedIn: fake.configuration.bambuStudio.path)
            await #expect(throws: missing) { try await engine.slice(failing) }
            // the toolkit also reads the printer's size out of Bambu Studio when it builds
            await #expect(throws: missing) { try await engine.liveRebuild(overrides: ["MODE": .text("internal")]) }
        }
    }
}
