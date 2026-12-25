import Core
import Foundation
import TestSupport
import simd
import Testing

@Suite struct JSONValues {
    @Test func roundTripKeepsEveryKind() throws {
        let value: JSONValue = ["name": "Box", "count": 3, "ratio": 0.25, "on": true, "none": nil, "list": [1, "two", [:]]]
        let again = try JSONValue(data: value.data())
        #expect(again == value)
        #expect(again["count"]?.intValue == 3)
        #expect(again["ratio"]?.doubleValue == 0.25)
        #expect(again["on"]?.boolValue == true)
        #expect(again["list"]?.arrayValue?.count == 3)
    }

    @Test func wholeNumbersAreWrittenWithoutAFraction() throws {
        #expect(String(decoding: try JSONValue.number(7).data(), as: UTF8.self) == "7")
    }

    @Test func aNumberIsNotReadAsABool() throws {
        #expect(try JSONValue(data: Data("1".utf8)) == .number(1))
        #expect(try JSONValue(data: Data("true".utf8)) == .bool(true))
    }
}

@Suite struct AgentEvents {
    static let events: [AgentEvent] = [
        .sessionStarted(id: "s1", model: "a-model"),
        .textDelta("Here is "),
        .message("the tray."),
        .thinking(""),
        .toolStarted(id: "t1", name: "mcp__3dpo__3dpo_build", input: [:]),
        .toolFinished(id: "t1", ok: true, detail: "built"),
        .permission(PermissionRequest(id: "p1", tool: "Bash", summary: "ls designs", input: ["command": "ls designs"])),
        .permissionWithdrawn(id: "p1"),
        .turnFinished(TurnResult(status: .cancelled, inputTokens: 10, outputTokens: 20, costUSD: 0.05)),
        .error(AgentFailure(message: "the agent exited", sessionEnded: true)),
    ]

    @Test(arguments: events)
    func roundTrip(event: AgentEvent) throws {
        let data = try JSONEncoder().encode(event)
        #expect(try JSONDecoder().decode(AgentEvent.self, from: data) == event)
    }

    @Test func readsTheHandWrittenForm() throws {
        let lines = [
            #"{"type":"textDelta","text":"Here is the tray."}"#,
            #"{"type":"toolStarted","id":"t1","name":"Write"}"#,
            #"{"type":"permission","id":"p1","tool":"Bash","summary":"ls designs"}"#,
            #"{"type":"turnFinished","status":"completed"}"#,
        ]
        let events = try lines.map { try JSONDecoder().decode(AgentEvent.self, from: Data($0.utf8)) }
        #expect(events == [
            .textDelta("Here is the tray."),
            .toolStarted(id: "t1", name: "Write", input: [:]),
            .permission(PermissionRequest(id: "p1", tool: "Bash", summary: "ls designs")),
            .turnFinished(TurnResult(status: .completed)),
        ])
    }

    @Test func anEventSaysWhatItIs() throws {
        let json = try JSONValue(data: JSONEncoder().encode(AgentEvent.permissionWithdrawn(id: "p1")))
        #expect(json == ["type": "permissionWithdrawn", "id": "p1"])
    }
}

@Suite struct DesignTypes {
    @Test func parameterValuesAreBareJSON() throws {
        let values: [String: ParameterValue] = ["WALL": .number(1.6), "ROUNDED": .flag(true), "LABEL": .text("M3"), "ORIGIN": .tuple([0, 2.5])]
        let json = try JSONValue(data: JSONEncoder().encode(values))
        #expect(json == ["WALL": 1.6, "ROUNDED": true, "LABEL": "M3", "ORIGIN": [0, 2.5]])
        #expect(try JSONDecoder().decode([String: ParameterValue].self, from: json.data()) == values)
    }

    @Test func anIterationSurvivesTheFile() throws {
        let first = Iteration(kind: .agent, agent: .codex, date: Date(timeIntervalSince1970: 1_798_000_000.75), summary: "A tray", codeHash: "abc")
        let iteration = Iteration(
            parent: first.id, kind: .restore, summary: "Back to iteration 1", codeHash: "abc",
            parameters: ["WALL": .number(2)],
            metrics: IterationMetrics(size: [100, 60, 25], volume: 31_400, triangles: 1_284,
                                      checks: [Check(name: "size", status: .stale, detail: "predates your change")],
                                      slice: DesignFixtures.slice(minutes: 49, grams: 36.2)),
            restoredFrom: first.id, turn: 3, kept: true, undone: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode([Iteration].self, from: encoder.encode([first, iteration])) == [first, iteration])
        #expect(first.date == Date(timeIntervalSince1970: 1_798_000_000))
    }

    @Test func transcriptItemsSurviveTheFile() throws {
        let items = [
            TranscriptItem(.user(text: "Make this hole bigger", selection: "Cylindrical face, ⌀4.20 mm hole", attachments: ["sketch.png"])),
            TranscriptItem(.assistant(text: "Done.")),
            TranscriptItem(.activity(ToolActivity(toolID: "t1", tool: "Write", running: "Writing the design", done: "Wrote the design", state: .failed))),
            TranscriptItem(.permission(PermissionCard(id: "p1", tool: "Bash", summary: "ls", state: .denied))),
            TranscriptItem(.note("Undid Agent Change.")),
            TranscriptItem(.error("The build failed.")),
            TranscriptItem(.iteration(UUID())),
        ]
        #expect(try JSONDecoder().decode([TranscriptItem].self, from: JSONEncoder().encode(items)) == items)
    }

    @Test func designLocationFollowsTheToolkitsLayout() {
        let location = DesignLocation(workingFolder: URL(filePath: "/work"), name: "tray")
        #expect(location.script.path == "/work/designs/tray/part.py")
        #expect(location.outputFolder.path == "/work/designs/tray/out")
    }

    @Test func workerOperationsMatchTheProtocolDocument() throws {
        let document = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(components: "docs", "worker-protocol.md")
        let text = try String(contentsOf: document, encoding: .utf8)
        for operation in WorkerOperation.allCases {
            #expect(text.contains("### `\(operation.rawValue)`"), "docs/worker-protocol.md has no section for \(operation.rawValue)")
        }
    }
}

@Suite @MainActor struct DesignStates {
    @Test func aControlShowsThePendingValue() {
        let state = DesignFixtures.trayValueDoesNotBuild()
        let dividers = state.parameters.first { $0.name == "DIVIDERS" }!
        #expect(state.value(of: dividers) == .number(40))
        #expect(dividers.value == .number(2))
    }

    @Test func parametersLockDuringATurnAndAPreview() {
        let state = DesignFixtures.tray()
        #expect(!state.parametersLocked)
        state.isTurnRunning = true
        #expect(state.parametersLocked)
        state.isTurnRunning = false
        state.previewing = state.iterations[0].id
        #expect(state.parametersLocked)
    }

    @Test func iterationsAreNumberedFromOne() {
        let state = DesignFixtures.tray()
        #expect(state.number(of: state.iterations[2].id) == 3)
        #expect(state.headIteration?.summary == "Round the inside corners of the compartments.")
        #expect(DesignFixtures.importedMesh().isPlainMesh)
        #expect(!state.isPlainMesh)
    }
}

@Suite struct ViewportMeshes {
    @Test func readsWhatThePythonWriterWrote() throws {
        let url = Bundle.module.resourceURL!.appending(components: "Resources", "python-writer.pkvm")
        let mesh = try ViewportMesh(contentsOf: url)
        #expect(mesh.isCAD)
        #expect(mesh.vertexCount == 8)
        #expect(mesh.triangleCount == 4)
        #expect(mesh.faces.map(\.triStart) == [0, 2])
        #expect(mesh.faces[0].area == 6)
        #expect(mesh.positions[6] == SIMD3(2, 3, 4))
        #expect(mesh.normals[0] == SIMD3(0, 0, -1))
        #expect(mesh.indices == [0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7])
        #expect(mesh.faceOfTriangle == [0, 0, 1, 1])
        #expect(mesh.edges == [ViewportMesh.Edge(index: 0, pointStart: 0, pointCount: 3, faces: [0], seam: false, smooth: true)])
        #expect(mesh.edgePoints.last == SIMD3(2, 3, 0))
        #expect(mesh.boundsMin == SIMD3(0, 0, 0))
        #expect(mesh.boundsMax == SIMD3(2, 3, 4))
    }

    @Test func aBoxHasSixFacesAndTwelveEdges() throws {
        let box = MeshFixtures.box(size: [40, 20, 10])
        #expect(box.faces.count == 6)
        #expect(box.edges.count == 12)
        #expect(box.triangleCount == 12)
        #expect(box.boundsMin == SIMD3(-20, -10, 0))
        #expect(box.boundsMax == SIMD3(20, 10, 10))
        #expect(box.faces[5].area == 800)
        // every triangle is wound counter-clockwise seen from outside
        let positions = box.positions, normals = box.normals, indices = box.indices
        for triangle in 0..<box.triangleCount {
            let (a, b, c) = (Int(indices[triangle * 3]), Int(indices[triangle * 3 + 1]), Int(indices[triangle * 3 + 2]))
            let winding = simd_cross(positions[b] - positions[a], positions[c] - positions[a])
            #expect(simd_dot(winding, normals[a]) > 0)
        }
        // every edge borders two different faces
        #expect(box.edges.allSatisfy { Set($0.faces).count == 2 })
    }

    @Test func writingAndReadingGiveTheSameMesh() throws {
        let box = MeshFixtures.box(size: [40, 20, 10])
        let again = try ViewportMesh(data: box.data)
        #expect(again == box)
        #expect(again.positions == box.positions)
        #expect(again.edges == box.edges)
    }

    @Test func aMeshReadFromAFileIsACopyOfIt() throws {
        /// The file that the memory holding `data` is mapped from. For other memory the system may name the next file along.
        func mappedFile(_ data: Data) -> String {
            var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
            let length = data.withUnsafeBytes {
                proc_regionfilename(getpid(), UInt64(UInt(bitPattern: $0.baseAddress)), &path, UInt32(path.count))
            }
            return String(decoding: path.prefix(Int(max(length, 0))), as: UTF8.self)
        }
        let box = MeshFixtures.box(size: [40, 20, 10])
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pkvm")
        defer { try? FileManager.default.removeItem(at: url) }
        try box.data.write(to: url)
        #expect(try mappedFile(Data(contentsOf: url, options: .alwaysMapped)).hasSuffix(url.lastPathComponent))
        let mesh = try ViewportMesh(contentsOf: url)
        #expect(mesh == box)
        #expect(!mappedFile(mesh.data).hasSuffix(url.lastPathComponent))
    }

    @Test func theFacesOfADesignInSeveralColoursSayWhichBodyTheyAreOn() throws {
        let box = MeshFixtures.box(size: [40, 20, 10])
        #expect(box.bodies.isEmpty && box.faces.allSatisfy { $0.body == nil })
        let coloured = MeshFixtures.box(size: [40, 20, 10], bodies: [.init(label: "block", colour: "#FFFFFF"), .init(label: "lid", colour: nil)])
        #expect(coloured.bodies.map(\.label) == ["block", "lid"] && coloured.faces.map(\.body) == [0, 0, 0, 0, 0, 1])
        let astray = [ViewportMesh.Face(index: 0, triStart: 0, triCount: 0, type: "plane", area: 0, body: 2)]
        #expect(throws: ViewportMesh.FormatError.self) {
            try ViewportMesh(positions: [], normals: [], indices: [], faces: astray, bodies: coloured.bodies, isCAD: true)
        }
    }

    @Test func aMeshSaysWhichSideIsTheFrontIfTheDesignDoes() throws {
        #expect(MeshFixtures.box(size: [40, 20, 10]).front == nil)
        for side in PartSide.allCases {
            #expect(MeshFixtures.box(size: [40, 20, 10], front: side).front == side)
        }
        // Up is no front, and a file can come from elsewhere.
        var data = MeshFixtures.box(size: [40, 20, 10], front: .plusX).data
        data.replaceSubrange(try #require(data.firstRange(of: Data(#""front":"+X""#.utf8))), with: Data(#""front":"+Z""#.utf8))
        #expect(throws: ViewportMesh.FormatError.self) { try ViewportMesh(data: data) }
    }

    @Test func theOtherSidesFollowFromTheFront() {
        #expect([PartSide.usualFront, .minusY.right, .minusY.back, .minusY.left] == [.minusY, .plusX, .plusY, .minusX])
        #expect([PartSide.plusX.right, .plusX.back, .plusX.left] == [.plusY, .minusX, .minusY])
    }

    @Test func aPlainMeshIsOnePickTarget() {
        let mesh = MeshFixtures.plainBox(size: [48, 48, 30])
        #expect(!mesh.isCAD)
        #expect(mesh.faces.count == 1)
        #expect(mesh.edges.isEmpty)
        #expect(Set(mesh.faceOfTriangle) == [0])
    }

    @Test func refusesWhatIsNotAMesh() {
        #expect(throws: ViewportMesh.FormatError.notAMesh) { try ViewportMesh(data: Data("solid part".utf8) + Data(count: 16)) }
        var newer = MeshFixtures.box(size: [1, 1, 1]).data
        newer[4] = 2
        #expect(throws: ViewportMesh.FormatError.unsupportedVersion(2)) { try ViewportMesh(data: newer) }
        let short = MeshFixtures.box(size: [1, 1, 1]).data.dropLast(8)
        #expect(throws: ViewportMesh.FormatError.truncated) { try ViewportMesh(data: Data(short)) }
    }

    /// A file with one triangle on three vertices, whose header or indices can be made to lie.
    static func file(_ header: [(String, String)] = [], indices: [UInt32] = [0, 1, 2]) -> Data {
        var json = """
            {"cad":true,"vertexCount":3,"triangleCount":1,"edgePointCount":2,"bounds":[[0,0,0],[1,1,0]],\
            "faces":[{"index":0,"triStart":0,"triCount":1,"type":"plane","area":0.5}],\
            "edges":[{"index":0,"pointStart":0,"pointCount":2}],\
            "buffers":{"positions":{"offset":0,"byteLength":36},"normals":{"offset":36,"byteLength":36},\
            "indices":{"offset":72,"byteLength":12},"edgePoints":{"offset":84,"byteLength":24}}}
            """
        for (honest, lie) in header {
            precondition(json.contains(honest))
            json = json.replacingOccurrences(of: honest, with: lie)
        }
        func bytes(_ numbers: [UInt32]) -> Data { numbers.map(\.littleEndian).withUnsafeBytes { Data($0) } }
        return Data("PKVM".utf8) + bytes([1, UInt32(json.utf8.count)]) + Data(json.utf8) + Data(count: 72) + bytes(indices) + Data(count: 24)
    }

    static let lies: [[(String, String)]] = [
        [(#""vertexCount":3"#, #""vertexCount":\#(Int.max)"#)],
        [(#""triangleCount":1"#, #""triangleCount":\#(Int.max / 2)"#)],
        [(#""edgePointCount":2"#, #""edgePointCount":\#(Int.min)"#)],
        [(#""vertexCount":3"#, #""vertexCount":-3"#), (#""byteLength":36"#, #""byteLength":-36"#)],
        [(#""offset":36"#, #""offset":\#(Int.max)"#)],
        [(#""offset":36"#, #""offset":-1"#)],
        [(#""triStart":0"#, #""triStart":\#(Int.max)"#)],
        [(#""triCount":1"#, #""triCount":\#(Int.max)"#), (#""triStart":0"#, #""triStart":1"#)],
        [(#""pointStart":0"#, #""pointStart":\#(Int.max)"#)],
        [(#""faces":[{"index":0"#, #""faces":[{"index":\#(Int(Int32.max) + 1)"#)],
        [(#""faces":[{"index":0"#, #""faces":[{"index":-1"#)],
    ]

    @Test(arguments: lies.indices)
    func refusesAHeaderWhoseNumbersCannotBeTrue(lie: Int) {
        #expect(throws: ViewportMesh.FormatError.self) { try ViewportMesh(data: Self.file(Self.lies[lie])) }
    }

    @Test func refusesATriangleOnAVertexThatIsNotThere() throws {
        let honest = try ViewportMesh(data: Self.file())
        #expect(honest.indices == [0, 1, 2] && honest.faceOfTriangle == [0])
        for vertex in [3, UInt32.max] {
            #expect(throws: ViewportMesh.FormatError.inconsistent("a triangle uses vertex \(vertex) of 3")) {
                try ViewportMesh(data: Self.file(indices: [0, vertex, 2]))
            }
        }
    }
}

@Suite struct DisplayUnitsTests {
    let english = Locale(identifier: "en_US")

    @Test func imperialIsTheChoiceUntilTheUserMakesOne() throws {
        let defaults = try #require(UserDefaults(suiteName: "DisplayUnitsTests-\(UUID())"))
        #expect(DisplayUnits.saved(in: defaults) == .imperial)
        DisplayUnits.metric.save(in: defaults)
        #expect(DisplayUnits.saved(in: defaults) == .metric)
    }

    @Test func aSizeReadsInInchesOrMillimetres() {
        #expect(DisplayUnits.imperial.sizeText(millimetres: [100, 60, 25.4], locale: english) == "3.94 × 2.36 × 1.00 in")
        #expect(DisplayUnits.imperial.sizeText(millimetres: [101.6, 50.8, 25.4], locale: english) == "4 × 2 × 1 in")
        #expect(DisplayUnits.metric.sizeText(millimetres: [100, 60, 25], locale: english) == "100 × 60 × 25 mm")
        #expect(DisplayUnits.metric.sizeText(millimetres: [100, 60, 25.4], locale: english) == "100.0 × 60.0 × 25.4 mm")
    }

    @Test func aThinWallKeepsAThirdDecimalInInches() {
        #expect(DisplayUnits.imperial.lengthText(millimetres: 1.6, locale: english) == "0.063 in")
        #expect(DisplayUnits.imperial.lengthText(millimetres: 50.8, locale: english) == "2 in")
        #expect(DisplayUnits.metric.lengthText(millimetres: 1.6, locale: english) == "1.6 mm")
    }

    @Test func aBoxsSidesReadAlikeAndAThinOneIsNotLost() {
        #expect(DisplayUnits.imperial.sizeText(millimetres: [100, 60, 25], locale: english) == "3.94 × 2.36 × 0.98 in")
        #expect(DisplayUnits.imperial.sizeText(millimetres: [100, 60, 1.6], locale: english) == "3.937 × 2.362 × 0.063 in")
        #expect(DisplayUnits.imperial.spokenSizeText(millimetres: [100, 60, 25], locale: english) == "3.94 by 2.36 by 0.98 inches")
        #expect(DisplayUnits.metric.spokenSizeText(millimetres: [100, 60, 25], locale: english) == "100 by 60 by 25 millimeters")
    }

    @Test func aFieldKeepsTheFractionThatWasTyped() {
        for (inches, text) in [(4, "4"), (3.375, "3.375"), (0.0625, "0.0625"), (0.1875, "0.1875"), (0.05, "0.05")] {
            #expect(DisplayUnits.imperial.editableNumber(millimetres: inches * 25.4, locale: english) == text)
        }
        #expect(DisplayUnits.imperial.editableNumber(millimetres: 100, locale: english) == "3.937")
        #expect(DisplayUnits.imperial.editableNumber(millimetres: 2, locale: english) == "0.079")
        #expect(DisplayUnits.metric.editableNumber(millimetres: 1.6, locale: english) == "1.6")
        #expect(DisplayUnits.metric.editableNumber(millimetres: 1.5875, locale: english) == "1.59")
    }

    @Test func aSmallFaceHasAnAreaAndVoiceOverHearsWords() {
        #expect(DisplayUnits.imperial.areaText(squareMillimetres: 3, locale: english) == "0.0047 sq in")
        #expect(DisplayUnits.imperial.spokenAreaText(squareMillimetres: 1500, locale: english) == "2.33 square inches")
        #expect(DisplayUnits.metric.spokenAreaText(squareMillimetres: 1500, locale: english) == "1,500 square millimeters")
    }

    @Test func theToolkitsWordsCanBeReadAloud() {
        func inches(_ text: String) -> String { DisplayUnits.imperial.spokenText(fromToolkit: text, locale: english) }
        #expect(inches("Flat face facing +Z") == "Flat face facing plus Z")
        #expect(inches("Cylindrical face, ⌀4.20 mm hole") == "Cylindrical face, diameter 0.165 inches hole")
        #expect(inches("center of area (-25.4, 0.0, 50.8) mm; area 645.2 mm2") == "center of area (minus 1, 0, 2) inches; area 1 square inches")
        #expect(inches("100.00 x 60.00 x 25.00 mm") == "3.94 by 2.36 by 0.98 inches")
        #expect(inches("a snap-fit in the lid, 2 of 3") == "a snap-fit in the lid, 2 of 3")
        #expect(DisplayUnits.metric.spokenText(fromToolkit: "(-25.4, 0.0) mm; area 645.2 mm2; 20 mm3", locale: english)
            == "(minus 25.4, 0.0) millimeters; area 645.2 square millimeters; 20 cubic millimeters")
    }

    @Test func whatIsTypedComesBackAsMillimetres() {
        #expect(DisplayUnits.imperial.millimetres(length: 4) == 101.6)
        #expect(DisplayUnits.metric.millimetres(length: 4) == 4)
        #expect(abs(DisplayUnits.imperial.length(millimetres: DisplayUnits.imperial.millimetres(length: 0.375)) - 0.375) < 1e-12)
    }

    @Test(arguments: [
        ("4", 4), ("0.75", 0.75), (".5", 0.5), ("1,000", 1000), (" 2 ", 2), ("-0.5", -0.5),
        ("1/2", 0.5), ("3/16", 0.1875), ("1 1/2", 1.5), ("1-1/2", 1.5), ("1  1 / 2", 1.5), ("-1/4", -0.25), ("-1 1/4", -1.25),
    ] as [(String, Double)]) func aNumberIsTypedTheWayItIsSaidInAWorkshop(text: String, number: Double) {
        func typed(_ text: String, _ units: DisplayUnits) -> Double { units.millimetres(typed: text, locale: english) ?? .nan }
        #expect(abs(typed(text, .imperial) - number * 25.4) < 1e-9 && abs(typed(text, .metric) - number) < 1e-9)
        // With a unit it is the same length whatever the setting is.
        for units in DisplayUnits.allCases {
            for inches in [" in", "in", "\"", "”", "″", " \"", " inches", " In."] { #expect(abs(typed(text + inches, units) - number * 25.4) < 1e-9, "\(text + inches)") }
            for metric in [" mm", "mm", " MM", " millimeters", " millimetres"] { #expect(abs(typed(text + metric, units) - number) < 1e-9, "\(text + metric)") }
        }
    }

    @Test(arguments: ["", " ", "abc", "in", "\"", "1/0", "1/", "/2", "1/2/3", "1 2", "1.5 1/2", "1/x", "4 cm", "4 in in", "4 in 2", "mm 4", "nan"])
    func whatIsNotALengthIsNotTaken(text: String) {
        for units in DisplayUnits.allCases { #expect(units.millimetres(typed: text, locale: english) == nil) }
    }

    @Test func aDecimalCommaIsReadWhereItIsWritten() {
        #expect(DisplayUnits.metric.millimetres(typed: "2,5 mm", locale: Locale(identifier: "de_DE")) == 2.5)
    }

    @Test func filamentLengthIsFeetOrMetresAndAreasAndVolumesFollow() {
        #expect(DisplayUnits.imperial.filamentLengthText(metres: 11.93, locale: english) == "39.1 ft")
        #expect(DisplayUnits.metric.filamentLengthText(metres: 11.93, locale: english) == "11.93 m")
        #expect(DisplayUnits.imperial.areaText(squareMillimetres: 1500, locale: english) == "2.33 sq in")
        #expect(DisplayUnits.imperial.volumeText(cubicMillimetres: 20_000, locale: english) == "1.22 cu in")
        #expect(DisplayUnits.metric.volumeText(cubicMillimetres: 20_000, locale: english) == "20,000 mm³")
    }

    @Test func theStatusLineGivesThePrintInTheUsersUnits() {
        let slice = SliceSummary(seconds: 49 * 60, grams: 36.2, metres: 11.93, layers: 125, presets: SlicePresets(machine: "m", process: "p", plate: "b"))
        #expect(Activity(.idle, "Sliced", figures: slice).line(in: .imperial) == "Sliced · 49 min · 36.2 g · 39.1 ft")
        #expect(Activity(.idle, "Sliced", figures: slice).line(in: .metric) == "Sliced · 49 min · 36.2 g · 11.93 m")
        #expect(Activity(.agentWorking, "Claude is writing…").line(in: .imperial) == "Claude is writing…")
    }

    /// The toolkit's own output, but for the last few lines, and what it should read as.
    static let toolkitText = [
        ("40.00 x 20.00 x 5.00 mm, as the design expects", "1.57 × 0.79 × 0.20 in, as the design expects"),
        ("40.00 x 20.00 x 5.00 mm, expected 40.00 x 20.00 x 6.00 mm (off in Z)", "1.57 × 0.79 × 0.20 in, expected 1.57 × 0.79 × 0.24 in (off in Z)"),
        ("31400 mm3; the design gives no expected volume, so it is unchecked", "1.92 cu in; the design gives no expected volume, so it is unchecked"),
        ("31400 mm3 is within the estimated 28000-34000 mm3", "1.92 cu in is within the estimated 1.71-2.07 cu in"),
        ("4000 mm3 is outside the estimated 10-20 mm3", "0.24 cu in is outside the estimated 0.00061-0.0012 cu in"),
        ("fits the 256 x 256 x 256 mm build volume", "fits the 10.08 × 10.08 × 10.08 in build volume"),
        ("1575 mm2 overhangs more than 45 degrees; turn the part another way up, chamfer the underside, or turn on supports",
         "2.44 sq in overhangs more than 45 degrees; turn the part another way up, chamfer the underside, or turn on supports"),
        ("1575 mm2 overhangs more than 45 degrees; supports are on and will hold it up",
         "2.44 sq in overhangs more than 45 degrees; supports are on and will hold it up"),
        ("0 mm2 of steep overhang", "0 sq in of steep overhang"),
        ("4 mm2 on the bed for a 100 mm tall part; it may tip, so widen the base or lay it down",
         "0.0062 sq in on the bed for a 3.94 in tall part; it may tip, so widen the base or lay it down"),
        ("Cylindrical face, ⌀4.20 mm hole", "Cylindrical face, ⌀0.165 in hole"),
        ("- radius 2.1 mm (diameter 4.2 mm), sweeps 360 degrees", "- radius 0.083 in (diameter 0.165 in), sweeps 360 degrees"),
        ("- axis: through (-9.0, 0.0, 0.29) mm along -Z", "- axis: through (-0.354, 0, 0.011) in along -Z"),
        ("half-angle 41.0 degrees, axis through (-9.0, 0.0, 1.79) mm along (0.577, 0.577, 0.577)",
         "half-angle 41.0 degrees, axis through (-0.354, 0, 0.07) in along (0.577, 0.577, 0.577)"),
        ("- center of area (-6.9, 0.0, 0.29) mm; area 7.7 mm2", "- center of area (-0.272, 0, 0.011) in; area 0.012 sq in"),
        ("- bounding box x -11.1..-6.9 mm, y -2.1..2.1 mm, z 0.0..0.58 mm", "- bounding box x -0.437..-0.272 in, y -0.083..0.083 in, z 0..0.023 in"),
        ("- borders: #6 cylinder r=2.1 mm concave; #8 plane facing +Z at z=3.0 mm", "- borders: #6 cylinder r=0.083 in concave; #8 plane facing +Z at z=0.118 in"),
        ("z 0.0..12.95 mm (30.0 x 16.0 x 12.95 mm). Z is up", "z 0..0.51 in (1.18 × 0.63 × 0.51 in). Z is up"),
        ("- point (12.00, -8.00, 20.00) mm, outward surface normal (0.00, 0.00, 1.00)", "- point (0.472, -0.315, 0.787) in, outward surface normal (0.00, 0.00, 1.00)"),
        ("- height above the bed: 20.00 mm of 20.00 mm", "- height above the bed: 0.787 in of 0.787 in"),
        ("Point at (12.00, -8.00, 30.00) mm", "Point at (0.472, -0.315, 1.18) in"),
        ("radius +0.05 mm per +0.1 mm", "radius +0.002 in per +0.004 in"),
        ("axis moves by (+0.2, +0, -0.2) mm per +0.2 mm", "axis moves by (+0.008, +0, -0.008) in per +0.008 in"),
        ("moves along its normal +X by +1e-05 mm", "moves along its normal +X by +0.00000039 in"),
        ("Scaled to 50 mm on the longest side.", "Scaled to 1.97 in on the longest side."),
        ("Added a 2 mm base, 1.5 mm wider all round.", "Added a 0.079 in base, 0.059 in wider all round."),
        ("Made a 13.03 mm peg, 20.0 mm long, for the 13.33 mm opening.", "Made a 0.513 in peg, 0.787 in long, for the 0.525 in opening."),
        ("Imported knob.3mf: 12 triangles, 48 × 48 × 30 mm. It has no CAD faces.", "Imported knob.3mf: 12 triangles, 1.89 × 1.89 × 1.18 in. It has no CAD faces."),
        ("a flat face at z = 25 mm\nand 6000.0 mm2 of it", "a flat face at z = 0.984 in\nand 9.3 sq in of it"),
    ]

    @Test(arguments: toolkitText) func theToolkitsSizesAreShownInInches(text: String, shown: String) {
        #expect(DisplayUnits.imperial.text(fromToolkit: text, locale: english) == shown)
        #expect(DisplayUnits.metric.text(fromToolkit: text, locale: english) == text)
    }

    @Test(arguments: [
        "0.20mm Standard @BBL P2S", "Bambu Lab P2S 0.4 nozzle", "Selected face #6 of 22 (index in part.faces()).", "1 solid(s), expected 2",
        "mesh volume differs from the solid by 1.2%", "sweeps 360 degrees", "Scaled to 150%.", "You changed WALL 1.6 → 2.", "125 layers",
        "Flat face facing (0.707, 0.000, 0.707)", "slower than 200 mm/s", "ValueError: WALL = 40 leaves no solid", "M3 x 8", "v1.2.3 mm", "",
    ]) func whatIsNotASizeIsLeftAlone(text: String) {
        #expect(DisplayUnits.imperial.text(fromToolkit: text, locale: english) == text)
    }

    @Test(arguments: [
        ("It seems object part.stl has floating cantilever. Please re-orient the object or enable support generation.",
         "Part of the model hangs in the air with nothing under it. Turn it another way up, or turn on supports."),
        ("It seems object Lid 2.stl has floating regions. Please re-orient the object or enable support generation.\n",
         "Part of “Lid 2.stl” starts in mid-air, joined to nothing below it. Turn it another way up, or turn on supports."),
        ("It seems object part.stl has large overhangs. Please re-orient the object or enable support generation.",
         "Part of the model leans out a long way with nothing under it. Turn it another way up, or turn on supports."),
        ("Model \"part.stl\" has 1 overhang region(s) that could not get support. Try adjusting the support settings or re-orienting the object.",
         "Supports could not reach 1 place where the model overhangs. Turn it another way up, or try the other kind of supports."),
        ("Model \"part.stl\" has 3 overhang region(s). Because \"Support on build plate only\" is enabled, supports cannot grow down to the build plate. Try turning this option off.",
         "Supports may only stand on the build plate, so 3 places where the model overhangs got none. Turn it another way up."),
        // Not known, so it is quoted. Its sizes are still the user's.
        ("Something new about a 25.4 mm wall.", "Bambu Studio says: “Something new about a 1 in wall.”"),
        ("", ""),
    ]) func bambuStudiosWarningsAreSaidPlainlyOrQuoted(warning: String, shown: String) {
        #expect(DisplayUnits.imperial.text(fromSlicer: warning, locale: english) == shown)
        #expect(DisplayUnits.metric.text(fromSlicer: warning, locale: english) == shown.replacing("a 1 in wall", with: "a 25.4 mm wall"))
    }

    @Test func sizesThatDifferLookDifferent() {
        #expect(DisplayUnits.imperial.text(fromToolkit: "100.00 x 60.00 x 25.00 mm, expected 100.15 x 60.00 x 25.00 mm (off in X)", locale: english)
            == "3.937 × 2.362 × 0.984 in, expected 3.943 × 2.362 × 0.984 in (off in X)")
        #expect(DisplayUnits.imperial.text(fromToolkit: "4000 mm3 is within the estimated 3900-4100 mm3", locale: english)
            == "0.244 cu in is within the estimated 0.238-0.250 cu in")
        #expect(DisplayUnits.imperial.text(fromToolkit: "25.40 x 25.40 x 25.40 mm, expected 25.40 x 25.40 x 30.00 mm (off in Z)", locale: english)
            == "1.00 × 1.00 × 1.00 in, expected 1.00 × 1.00 × 1.18 in (off in Z)")
        #expect(DisplayUnits.imperial.sizeText(millimetres: [25.4, 25.4, 0.01], locale: english) == "1.0000 × 1.0000 × 0.0004 in")
    }

    @Test func aLengthThatIsThereIsNeverZero() {
        #expect(DisplayUnits.imperial.lengthText(millimetres: 0.01, locale: english) == "0.00039 in")
        #expect(DisplayUnits.imperial.volumeText(cubicMillimetres: 5, locale: english) == "0.00031 cu in")
        #expect(DisplayUnits.imperial.lengthText(millimetres: -0.0, locale: english) == "0 in")
    }

    @Test func theGridIsInchSquaresOrTenMillimetreSquares() {
        #expect(DisplayUnits.imperial.gridSpacing == 25.4)
        #expect(DisplayUnits.metric.gridSpacing == 10)
    }
}
