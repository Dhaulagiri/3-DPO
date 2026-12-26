import Core
import Foundation

/// An engine that needs no Python. Every design is a box: its size comes from the first three
/// numeric parameters in the code (`NAME = number` at the start of a line), it sits on the bed,
/// and it has six faces. That is enough to drive a session through builds, tweaks, selections
/// and slices and to assert on what was asked of the engine.
///
/// Four markers in a design's code steer it, so a scripted session can cause a failure just by
/// what its recorded `part.py` contains:
///
/// - `FAKE_BUILD_ERROR`: the full build fails outright.
/// - `FAKE_CHECK_FAIL`: the build works and its size check fails.
/// - `FAKE_OVERHANG`: the part overhangs, as after `setOverhangs`. An imported file's name is in
///   the code, so a file of this name is a model that overhangs.
/// - `FAKE_COLOURS`: the box is in two colours, a white "block" and a red "lid", which `printer.toml`
///   can change as it can for the toolkit.
///
/// A design whose code loads an outline file, `outlines.load("logo.outline.json")`, does not
/// build without it, as in the toolkit.
public actor FakeEngine: Engine {
    public nonisolated let design: DesignLocation

    /// The name of every call, in order: "live", "full", "params", "apply", "describe",
    /// "spot", "resolve", "import", "mesh", "trace", "place", "fit test", "split", "slice", "help".
    public private(set) var calls: [String] = []
    private var overhangs = false
    private var projectSupports = Supports.off
    private var isColoured = false
    private var dearColours = false
    /// Parameter values that do not build, for `liveRebuild` and `apply` followed by a build.
    private var valuesThatDoNotBuild: [String: Double] = [:]
    private var sliceError: String?
    private var layersError: String?
    private var layersPause = Duration.zero
    private var importDetails: (attribution: SourceAttribution?, description: String?, project: ProjectInfo?)
    /// Every slice that was asked for, in order.
    public private(set) var sliceRequests: [SliceRequest] = []
    private var fits = CopyPlacement.most
    private var bedProblem: String?
    private var missingQualities: [PrintQuality: String] = [:]
    public private(set) var meshOperations: [MeshOperation] = []
    public private(set) var traces: [TraceRequest] = []
    private var lastBuildSucceeded = false
    /// Every split that was asked for, in order.
    public private(set) var splits: [(cuts: [SplitCut]?, pegs: PegFit)] = []
    private var canSplit = false
    private var splitError: String?
    private var splitBeds = 0

    public static let buildErrorMarker = "FAKE_BUILD_ERROR"
    public static let checkFailMarker = "FAKE_CHECK_FAIL"
    public static let overhangMarker = "FAKE_OVERHANG"
    public static let coloursMarker = "FAKE_COLOURS"
    /// In the code of a design that came from a model file: its mesh is a plain one.
    public static let importedMarker = "# imported from"
    static let faceNames = ["left", "right", "front", "back", "bottom", "top"]
    public static let defaultSize: [Double] = [40, 20, 10]

    public init(design: DesignLocation) {
        self.design = design
    }

    /// Makes a parameter value one that does not build.
    public func setDoesNotBuild(_ parameter: String, at value: Double) {
        valuesThatDoNotBuild[parameter] = value
    }

    /// Gives every part an overhang, which its check warns of unless the design has supports.
    public func setOverhangs(_ overhangs: Bool) { self.overhangs = overhangs }

    /// What an imported project prints with as its designer set it up.
    public func setProjectSupports(_ supports: Supports) { projectSupports = supports }

    /// Builds every part in two colours, as one with `coloursMarker` in its code is.
    public func setColoured(_ isColoured: Bool) { self.isColoured = isColoured }

    /// Has the check of what the colours cost warn.
    public func setDearColours(_ dear: Bool) { dearColours = dear }

    /// Has only so many copies fit on the bed, whatever their size.
    public func setCopiesThatFit(_ fits: Int) { self.fits = fits }

    /// Has what is printed together not be printable, for this reason, or printable again with `nil`.
    public func setBedProblem(_ problem: String?) { bedProblem = problem }

    /// Makes the next splits fail with this message, or work again with `nil`.
    public func setSplitError(_ message: String?) { splitError = message }

    /// Has the printer lack a print quality, and says why.
    public func setMissing(_ quality: PrintQuality, because problem: String) { missingQualities[quality] = problem }

    /// Makes the next slices fail with this message, or work again with `nil`.
    public func setSliceError(_ message: String?) {
        sliceError = message
    }

    /// Makes the reading of layers take a while, or fail.
    public func setLayers(pause: Duration = .zero, error: String? = nil) { (layersPause, layersError) = (pause, error) }

    /// What the next imported file is found to carry. The shape is always the same box. With a
    /// `project`, a stand-in for the project's own file is left where the toolkit leaves it.
    public func setImport(attribution: SourceAttribution? = nil, description: String? = nil, project: ProjectInfo? = nil) {
        importDetails = (attribution, description, project)
    }

    // MARK: Engine

    public func liveRebuild(overrides: [String: ParameterValue]) async throws -> LiveRebuild {
        calls.append("live")
        var values = Self.numbers(in: code())
        for (name, value) in overrides {
            guard let number = value.number, let index = values.firstIndex(where: { $0.name == name }) else { continue }
            values[index].value = number
        }
        if let failure = failure(for: values) { return .doesNotBuild(failure) }
        let size = Self.size(from: values)
        let (bodies, filaments) = colours()
        return .built(LiveMesh(mesh: Self.box(size, bodies), size: size, seconds: 0.001, bodies: bodies, filaments: filaments, colourCost: Self.cost(size, bodies, filaments)))
    }

    public func fullBuild(_ options: BuildOptions) async throws -> FullBuild {
        calls.append("full")
        lastBuildSucceeded = false
        guard let code = try? String(contentsOf: design.script, encoding: .utf8) else {
            return .failed(BuildFailure(message: "FileNotFoundError: no part.py in the design folder"))
        }
        if code.contains(Self.buildErrorMarker) {
            return .failed(BuildFailure(message: "ValueError: the fake engine was told this design does not build", trace: "part.py, line 1"))
        }
        for match in code.matches(of: /outlines\.load\("([^"]+)"\)/) where !FileManager.default.fileExists(atPath: design.folder.appending(path: String(match.1)).path) {
            return .failed(BuildFailure(message: "FileNotFoundError: [Errno 2] No such file or directory: '\(match.1)'"))
        }
        let values = Self.numbers(in: code)
        if let failure = failure(for: values) { return .failed(failure) }
        let size = Self.size(from: values)
        let volume = size.reduce(1, *)
        let sizeFails = code.contains(Self.checkFailMarker)
        var checks = [
            Check(name: "valid solid", status: .ok, detail: "one closed solid"),
            Check(name: "size", status: sizeFails ? .fail : .ok,
                  detail: sizeFails ? "the size is not what EXPECT says" : size.map { String(format: "%g", $0) }.joined(separator: " x ") + " mm, as expected"),
            Check(name: "volume", status: .ok, detail: String(format: "%.0f mm3, within the expected range", volume)),
            Self.fitsPrinter(size),
        ]
        try FileManager.default.createDirectory(at: design.outputFolder, withIntermediateDirectories: true)
        let stl = design.outputFolder.appending(component: "part.stl")
        try Data("solid fake\nendsolid fake\n".utf8).write(to: stl)
        // Each body of a design in several colours, as the toolkit leaves them for the slicer.
        let bodiesFolder = design.outputFolder.appending(component: "bodies")
        try? FileManager.default.removeItem(at: bodiesFolder)
        for (number, body) in colours().bodies.enumerated() {
            try FileManager.default.createDirectory(at: bodiesFolder, withIntermediateDirectories: true)
            try Data("solid \(body.label)\nendsolid \(body.label)\n".utf8).write(to: bodiesFolder.appending(component: "\(number + 1).stl"))
        }
        var preview: URL?
        if options.renderPreview {
            preview = design.outputFolder.appending(component: "preview.png")
            try Data().write(to: preview!)
        }
        if overhangs || code.contains(Self.overhangMarker) {
            let designers = options.designersProject != nil
            let held = (designers ? projectSupports : supports()) != .off
            let detail = switch (designers, held) {
            case (false, false): "turn on supports"
            case (false, true): "supports are on"
            case (true, false): "the designer’s settings print it without supports; to add them, slice with 3-DPO’s own settings"
            case (true, true): "the designer’s supports will hold it up"
            }
            checks.append(Check(name: "overhangs", status: held ? .ok : .warn, detail: detail))
        }
        lastBuildSucceeded = !sizeFails && Self.fitsPrinter(size).status == .ok
        canSplit = !sizeFails
        let effects = values.prefix(3).enumerated().map { axis, value in
            ParameterEffect(parameter: value.name, faces: [axis * 2, axis * 2 + 1])
        }
        let isImported = code.contains(Self.importedMarker)
        let (bodies, filaments) = colours()
        let cost = Self.cost(size, bodies, filaments)
        if let cost {
            checks.append(Check(name: ColourCost.check, status: dearColours ? .warn : .ok, detail: "about \(cost.changes) changes of filament"))
        }
        return .built(BuildReport(size: size, volume: volume, triangles: 12, checks: checks,
                                  mesh: isImported ? MeshFixtures.plainBox(size: size) : Self.box(size, bodies),
                                  stl: stl, step: nil, preview: preview, parameterEffects: isImported ? [] : effects,
                                  faces: isImported ? [] : Self.faceNames.map { NamedFace(label: "Flat face on the \($0)", place: "of the box") },
                                  bodies: bodies, filaments: filaments, colourCost: cost,
                                  qualities: DesignFixtures.qualities.map { offer in missingQualities[offer.quality].map { QualityOffer(offer.quality, problem: $0) } ?? offer }))
    }

    public func parameters() async throws -> ParameterList {
        calls.append("params")
        let parameters = Self.numbers(in: code()).map {
            Parameter(name: $0.name, value: .number($0.value), kind: .length, unit: "mm", line: $0.line)
        }
        return ParameterList(parameters: parameters, expectationFollowsParameters: true)
    }

    public func apply(overrides: [String: ParameterValue]) async throws {
        calls.append("apply")
        var lines = code().components(separatedBy: "\n")
        for value in Self.numbers(in: code()) {
            guard let number = overrides[value.name]?.number else { continue }
            lines[value.line - 1] = "\(value.name) = \(Self.text(number))"
        }
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: design.script, atomically: true, encoding: .utf8)
    }

    public func describeFace(_ pick: FacePick) async throws -> FaceReference {
        calls.append("describe")
        let name = Self.faceNames.indices.contains(pick.face) ? Self.faceNames[pick.face] : "unknown"
        let bodies = colours().bodies
        return FaceReference(label: "Flat face on the \(name)", description: "A flat face on the \(name) of the box.",
                             signature: FaceSignature(type: "plane", vector: [Double(pick.face)]),
                             body: name == "top" ? bodies.last?.label : bodies.first?.label)
    }

    /// In the toolkit's words, or as many of them as a box needs.
    public func describeSpot(_ pick: FacePick) async throws -> SpotReference? {
        calls.append("spot")
        guard let point = pick.point, point.count == 3 else { return nil }
        let size = Self.size(from: Self.numbers(in: code()))
        // The box is centred in x and y and stands on the bed.
        let low = [-size[0] / 2, -size[1] / 2, 0], high = [size[0] / 2, size[1] / 2, size[2]]
        func mm(_ value: Double) -> String { String(format: "%.2f mm", value) }
        let position = "position (\(point.map { String(format: "%.2f", $0) }.joined(separator: ", "))) mm"
        if code().contains(Self.importedMarker) {
            let sides = (0..<3).map { "\(mm(point[$0] - low[$0])) from the \(Self.faceNames[$0 * 2]) and \(mm(high[$0] - point[$0])) from the \(Self.faceNames[$0 * 2 + 1])" }
            return SpotReference(
                label: "Point on the model",
                description: "- a point on the surface of an imported mesh\n- \(position)\n- from the sides of the model's bounding box: \(sides.joined(separator: ", "))",
                point: point, normal: pick.normal, signature: FaceSignature(type: "point", vector: point))
        }
        guard Self.faceNames.indices.contains(pick.face) else { return nil }
        let axis = pick.face / 2, isHigh = pick.face % 2 == 1
        guard abs(point[axis] - (isHigh ? high : low)[axis]) <= 0.5 else { return nil }
        var normal = [0.0, 0, 0]
        normal[axis] = isHigh ? 1 : -1
        let edges = (0..<3).filter { $0 != axis }.map { side in
            let (before, after) = (point[side] - low[side], high[side] - point[side])
            return "\(mm(min(before, after))) from the \(Self.faceNames[side * 2 + (after < before ? 1 : 0)]) edge"
        }
        let name = Self.faceNames[pick.face]
        return SpotReference(
            label: "Flat face on the \(name)",
            description: "- face #\(pick.face) of 6, the flat face on the \(name) of the box\n- \(position), where the surface is facing \(isHigh ? "+" : "-")\(["X", "Y", "Z"][axis])\n- \(edges.joined(separator: " and ")) of this face",
            point: point, normal: normal, signature: FaceSignature(type: "plane", vector: [Double(pick.face)]))
    }

    public func resolve(_ signature: FaceSignature) async throws -> Int? {
        calls.append("resolve")
        guard signature.type == "plane", let face = signature.vector.first.map(Int.init), (0..<6).contains(face) else { return nil }
        return face
    }

    /// Plate 1 of a project is 30 mm long, and each plate after it 10 mm longer.
    public func importMesh(from file: URL, plate: Int?) async throws -> MeshImport {
        calls.append("import")
        let plates = importDetails.project?.plates.count ?? 1
        if let plate, !(1...plates).contains(plate) {
            throw EngineError.requestFailed(message: "There is no plate \(plate). The file has \(plates).")
        }
        let chosen = plates > 1 ? plate ?? 1 : nil
        let mesh = (chosen ?? 1) == 1 ? "source.stl" : "source-plate-\(chosen!).stl"
        let length = 30 + 10 * ((chosen ?? 1) - 1)
        let size: [Double] = [Double(length), 20, 10]
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try "\(Self.importedMarker) \(file.lastPathComponent), loads \(mesh)\nLENGTH = \(length)\nWIDTH = 20\nHEIGHT = 10\n"
            .write(to: design.script, atomically: true, encoding: .utf8)
        try Data("solid fake\nendsolid fake\n".utf8).write(to: design.folder.appending(component: mesh))
        if importDetails.project != nil {
            let project = design.folder.appending(components: "source", "model.3mf")
            try FileManager.default.createDirectory(at: project.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fake project".utf8).write(to: project)
        }
        return MeshImport(triangles: 12, size: size, volume: size.reduce(1, *), attribution: importDetails.attribution,
                          descriptionText: importDetails.description, project: importDetails.project, plate: chosen)
    }

    public func meshOperation(_ operation: MeshOperation) async throws -> MeshOperationResult {
        calls.append("mesh")
        meshOperations.append(operation)
        let values = Self.numbers(in: code())
        let size = Self.size(from: values)
        switch operation {
        case .measure:
            let measurement = MeshMeasurement(size: size, volume: size.reduce(1, *), triangles: 12, bodies: 1,
                                              flatBottomArea: size[0] * size[1], openings: [])
            return MeshOperationResult(summary: "Measured the part.", changedDesign: false, measurement: measurement)
        case .addBase(let thickness, _):
            if values.count >= 3 { try await setNumber(values[2].name, to: values[2].value + thickness) }
            return MeshOperationResult(summary: "Added a \(Self.text(thickness)) mm base.", changedDesign: true)
        case .scale(let scale):
            let factor = scale.factor(for: size) ?? 1
            if let side = size.max(), side * factor > 256 {
                throw EngineError.requestFailed(message: "DesignError: The part would be too big for the printer.")
            }
            for value in values.prefix(3) { try await setNumber(value.name, to: value.value * factor) }
            return MeshOperationResult(summary: "Scaled the part by \(Self.text(factor)).", changedDesign: true)
        case .fitTo:
            return MeshOperationResult(summary: "The fake part has no openings to fit.", changedDesign: false)
        }
    }

    /// Writes an outline file of one square, its side the size asked for, named as the toolkit
    /// names it and never in place of one that says something else.
    public func trace(_ request: TraceRequest) async throws -> TraceResult {
        calls.append("trace")
        traces.append(request)
        let picture = design.workingFolder.appending(path: request.picture)
        guard FileManager.default.fileExists(atPath: picture.path) else {
            throw EngineError.requestFailed(message: "TraceError: There is no picture at \(request.picture).")
        }
        let side: Double = switch request.size { case .width(let width): width; case .height(let height): height }
        let half = side / 2
        let text = #"{"format":1,"picture":"\#(picture.lastPathComponent)","width":\#(side),"height":\#(side),"shapes":[{"outer":[[-\#(half),-\#(half)],[\#(half),-\#(half)],[\#(half),\#(half)],[-\#(half),\#(half)]],"holes":[]}]}"#
        let stem = picture.deletingPathExtension().lastPathComponent.lowercased()
        var number = 1, file: URL
        repeat {
            file = design.folder.appending(component: (number == 1 ? stem : "\(stem)-\(number)") + TraceResult.fileSuffix)
            number += 1
        } while (try? String(contentsOf: file, encoding: .utf8)).map { $0 != text } ?? false
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        let size = "\(Self.text(side)) x \(Self.text(side)) mm"
        return TraceResult(file: file.lastPathComponent, summary: "Traced the dark parts of \(picture.lastPathComponent): 1 piece with 0 holes, \(size).")
    }

    /// In a row to the left, as far apart as the toolkit has them.
    public func place(copies: Int, size: [Double], filaments: Int) async throws -> CopyPlacement {
        calls.append("place")
        return CopyPlacement(fits: fits, offsets: (0..<min(copies, fits)).map { [Float(-$0) * (Float(size[0]) + 6), 0] })
    }

    /// The object's copies as by themselves, and each of the others in a row to the right of it. They
    /// fit while there are no more objects than copies fit.
    public func place(_ title: String, copies: Int, size: [Double], filaments: [ProjectFilament], with others: [PlacedWith]) async throws -> BedPlacement {
        calls.append("place")
        var room = fits, edge = Float(size[0]) / 2
        func take(_ count: Int) -> Int {
            defer { room -= min(count, room) }
            return min(count, room)
        }
        let own = take(copies)
        var problem = bedProblem ?? (own < copies ? "Only \(own) of the \(copies) copies of “\(title)” fit on the bed with the rest." : nil)
        let placed = others.map { other in
            let fitting = take(other.copies), width = Float(other.size[0])
            if fitting < other.copies, problem == nil { problem = "“\(other.name)” does not fit on the bed with the rest." }
            let offsets = (0..<fitting).map { _ in
                defer { edge += width + 6 }
                return SIMD2<Float>(edge + 6 + width / 2, 0)
            }
            return CopyPlacement(fits: fitting, offsets: offsets)
        }
        return BedPlacement(
            own: CopyPlacement(fits: own, offsets: (0..<own).map { [Float(-$0) * (Float(size[0]) + 6), 0] }), others: placed, problem: problem)
    }

    /// What the app keeps of an added design, as the toolkit reads it.
    private struct KeptPiece: Decodable {
        struct Body: Decodable { var label: String; var colour: String?; var filament: String? }
        var name: String
        var filament: String
        var colour: String?
        var bodies: [Body]?
    }

    /// A strip with the clearances of the toolkit, which needs a `fit_test.py` that names a parameter
    /// of the design. One with `buildErrorMarker` in it does not work.
    public func fitTest(around: Double?) async throws -> FitTestBuild {
        calls.append("fit test")
        let script = (try? String(contentsOf: design.folder.appending(component: FitTest.script), encoding: .utf8)) ?? ""
        guard let name = script.firstMatch(of: /CLEARANCE = "([A-Z_]+)"/).map({ String($0.1) }), !script.contains(Self.buildErrorMarker),
              let own = Self.numbers(in: code()).first(where: { $0.name == name })?.value else {
            throw EngineError.requestFailed(message: "DesignError: The fake engine cannot make this fit test piece.")
        }
        let middle = around ?? own, step = middle < 0.5 ? 0.05 : 0.1, first = max(middle - 2 * step, 0)
        let folder = design.outputFolder.appending(component: "fit-test")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let preview = folder.appending(component: "preview.png")
        try Data("fake preview".utf8).write(to: preview)
        let size: [Double] = [90, 40, 6]
        return FitTestBuild(
            parameter: name, clearances: (0..<5).map { ((first + Double($0) * step) * 1000).rounded() / 1000 }, how: "Press the loose lid into each box.",
            size: size, checks: [Check(name: "valid solid", status: .ok, detail: "two closed solids")], mesh: MeshFixtures.box(size: size), preview: preview)
    }

    private static let largest = 256.0

    private static func fitsPrinter(_ size: [Double]) -> Check {
        let fits = size.allSatisfy { $0 <= largest }
        return Check(name: Check.fitsPrinter, status: fits ? .ok : .fail,
                     detail: fits ? "fits the 256 x 256 x 256 mm build volume" : "exceeds the 256 x 256 x 256 mm build volume; make it smaller, or split it into pieces")
    }

    /// Cuts the box as asked, and puts each piece on a bed of its own, with two pegs for each cut on the first.
    public func split(cuts asked: [SplitCut]?, pegs fit: PegFit) async throws -> SplitLayout {
        calls.append("split")
        splits.append((asked, fit))
        splitBeds = 0
        if let splitError { throw EngineError.requestFailed(message: splitError) }
        guard canSplit else { throw EngineError.requestFailed(message: "DesignError: The design does not build.") }
        let size = Self.size(from: Self.numbers(in: code())), low = [-size[0] / 2, -size[1] / 2, 0]
        var cuts = asked ?? SizeSide.allCases.flatMap { side in
            let length = size[side.index], count = Int((length / 250).rounded(.up))
            return (1..<max(count, 1)).map { SplitCut(side, at: low[side.index] + length * Double($0) / Double(count)) }
        }
        if cuts.isEmpty, let side = SizeSide.allCases.max(by: { size[$0.index] < size[$1.index] }) {
            cuts = [SplitCut(side, at: low[side.index] + size[side.index] / 2)]
        }
        cuts = SplitChoice(cuts: cuts).cuts
        for (number, cut) in cuts.enumerated() where cut.at - low[cut.axis.index] < 5 || low[cut.axis.index] + size[cut.axis.index] - cut.at < 5 {
            throw EngineError.requestFailed(message: "Cut \(number + 1) does not go through the object.")
        }
        let names: [SizeSide: (String, String)] = [.x: ("left", "right"), .y: ("front", "back"), .z: ("bottom", "top")]
        func parts(_ side: SizeSide) -> [(length: Double, name: String?)] {
            let edges = [low[side.index]] + cuts.filter { $0.axis == side }.map(\.at) + [low[side.index] + size[side.index]]
            return (0..<edges.count - 1).map { place in
                let name = edges.count == 2 ? nil : place == 0 ? names[side]!.0 : place == edges.count - 2 ? names[side]!.1 : "middle"
                return (edges[place + 1] - edges[place], name)
            }
        }
        let bodies = colours().bodies
        var pieces: [SplitLayout.Piece] = []
        for z in parts(.z) { for y in parts(.y) { for x in parts(.x) {
            let own = [x.length, y.length, z.length], number = pieces.count + 1
            pieces.append(SplitLayout.Piece(
                number: number, name: [x.name, y.name, z.name].compactMap(\.self).joined(separator: ", "), size: own, volume: own.reduce(1, *),
                bed: number, place: SIMD2(128, 128), checks: [Self.fitsPrinter(own)], mesh: Self.box(own, bodies), colours: bodies.isEmpty ? [nil] : bodies.map(\.colour)))
        } } }
        let tooBig = pieces.first { $0.checks.failOnlyOnSize }
        splitBeds = tooBig == nil ? pieces.count : 0
        return SplitLayout(
            cuts: cuts, low: low, high: zip(low, size).map(+), clearance: fit == .tight ? 0.1 : fit == .loose ? 0.25 : 0.15, pieces: pieces,
            pegs: [SplitLayout.Peg(across: 8, bed: 1, places: cuts.indices.flatMap { [SIMD2(20 + Float($0) * 20, 20), SIMD2(20 + Float($0) * 20, 50)] }, mesh: MeshFixtures.box(size: [8, 20, 8]))],
            joints: cuts.indices.map { SplitLayout.Joint(pieces: [$0 + 1, $0 + 2], pegs: [8, 8]) }, beds: pieces.count,
            problem: tooBig.map { "Piece \($0.number), \($0.name), is still too big for the printer." },
            bands: cuts.map { cut in MeshFixtures.box(size: SizeSide.allCases.map { $0 == cut.axis ? 1.2 : size[$0.index] + 1 }) })
    }

    public func slice(_ request: SliceRequest) async throws -> SliceResult {
        calls.append("slice")
        sliceRequests.append(request)
        if case .bed(let bed) = request.source {
            if let sliceError { throw EngineError.sliceFailed(message: sliceError) }
            guard (1...max(splitBeds, 1)).contains(bed), splitBeds > 0 else { throw EngineError.sliceFailed(message: "There is no bed \(bed).") }
            let folder = design.outputFolder.appending(components: "split", "bed-\(bed)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(component: "\(design.name)-bed-\(bed).gcode.3mf")
            try Data("fake sliced bed \(bed)".utf8).write(to: file)
            return SliceResult(summary: SliceSummary(
                seconds: 3600, grams: 50, metres: 17, layers: 60, presets: SlicePresets(machine: "Bambu Lab P2S 0.4 nozzle", process: "0.20mm Standard @BBL P2S", plate: "Textured PEI Plate"),
                filaments: [FilamentUsage(slot: 1, name: "Bambu PLA Basic @BBL P2S", grams: 50, metres: 17, colour: nil, wastedGrams: 0)],
                supports: supports(), filamentChanges: 0, wastedGrams: 0, changeSeconds: 0, copies: 1, quality: settings()?.quality ?? .standard), file: file)
        }
        if let sliceError { throw EngineError.sliceFailed(message: sliceError) }
        if case .design = request.source, !lastBuildSucceeded {
            throw EngineError.sliceFailed(message: "the design has not been built, or its checks failed")
        }
        if request.source == .fitTest {
            let file = design.outputFolder.appending(components: "fit-test", "\(design.name)-fit-test.gcode.3mf")
            try Data("fake sliced fit test piece".utf8).write(to: file)
            return SliceResult(summary: SliceSummary(
                seconds: 1190, grams: 6.3, metres: 2.1, layers: 30,
                presets: SlicePresets(machine: "Bambu Lab P2S 0.4 nozzle", process: "0.20mm Standard @BBL P2S", plate: "Textured PEI Plate"),
                filaments: [FilamentUsage(slot: 1, name: "Bambu PLA Basic @BBL P2S", grams: 6.3, metres: 2.1)], supports: supports()), file: file)
        }
        if request.copies > fits { throw EngineError.sliceFailed(message: "Only \(fits) of the \(request.copies) copies fit on the bed.") }
        if let bedProblem, !request.others.isEmpty { throw EngineError.sliceFailed(message: bedProblem) }
        // Like the toolkit, it reads what is kept of each added design from the folder it is given.
        var others: [PrintedOther] = [], othersFilaments: [ProjectFilament] = []
        for other in request.others {
            guard let kept = try? JSONDecoder().decode(KeptPiece.self, from: Data(contentsOf: other.folder.appending(component: AddedDesign.Kept.piece))) else {
                throw EngineError.sliceFailed(message: "What is kept of a design added to this print cannot be read.")
            }
            let bodies = kept.bodies.flatMap { $0.isEmpty ? nil : $0 }
            let files = bodies.map { $0.indices.map { AddedDesign.Kept.bodyPath($0 + 1) } } ?? [AddedDesign.Kept.stl]
            guard files.allSatisfy({ FileManager.default.fileExists(atPath: other.folder.appending(path: $0).path) }) else {
                throw EngineError.sliceFailed(message: "What is kept of “\(kept.name)” is incomplete. Remove it from the print and add it again.")
            }
            others.append(PrintedOther(name: kept.name, copies: other.copies))
            othersFilaments += bodies.map { $0.map { ProjectFilament(slot: 0, name: $0.filament ?? kept.filament, colour: $0.colour) } }
                ?? [ProjectFilament(slot: 0, name: kept.filament, colour: kept.colour)]
        }
        // An added design counts as a small block of each.
        let volume = Self.size(from: Self.numbers(in: code())).reduce(1, *) * Double(request.copies) + Double(others.map(\.copies).reduce(0, +)) * 1000
        // Like the toolkit, it reads the choice from the design's folder, and a project has its own.
        var supports = projectSupports
        var offer: QualityOffer?
        if case .design = request.source {
            supports = self.supports()
            let quality = settings()?.quality ?? .standard
            if let problem = missingQualities[quality] { throw EngineError.sliceFailed(message: problem) }
            offer = DesignFixtures.qualities.first { $0.quality == quality }
        }
        let layer = offer?.layer ?? 0.2, solid = Double((offer?.walls ?? 2) * 5 + (offer?.infill ?? 15)) / 25
        let grams = (volume * 0.00124 * (supports == .off ? 0.4 : 0.5) * solid * 10).rounded() / 10
        let metres = (grams / 2.98 * 100).rounded() / 100
        try FileManager.default.createDirectory(at: design.outputFolder, withIntermediateDirectories: true)
        let file = design.outputFolder.appending(component: "\(design.name).gcode.3mf")
        try Data("fake sliced file".utf8).write(to: file)
        // What two colours cost: grams of each wasted at every change of filament.
        // A project uses every slot it has, in the colour and the filament asked for or else its own.
        var (bodies, wanted) = if case .design = request.source { colours() } else {
            ([DesignBody](), (importDetails.project?.filaments ?? []).map {
                ProjectFilament(slot: $0.slot, name: request.filamentForSlot[$0.slot] ?? $0.name, colour: request.colourForSlot[$0.slot] ?? $0.colour)
            })
        }
        // The same filament in the same colour is loaded once.
        for filament in othersFilaments where !wanted.contains(where: { $0.name == filament.name && $0.colour == filament.colour }) {
            wanted.append(ProjectFilament(slot: wanted.count + 1, name: filament.name, colour: filament.colour))
        }
        let several = wanted.count > 1, alone = request.source == .design ? nil : wanted.first
        let filaments = several
            ? wanted.map { FilamentUsage(slot: $0.slot, name: $0.name, grams: grams / 2 + 1, metres: metres / 2, colour: $0.colour, wastedGrams: 1) }
            : [FilamentUsage(slot: alone?.slot ?? 1, name: alone?.name ?? "Bambu PLA Basic @BBL P2S", grams: grams, metres: metres, colour: alone?.colour, wastedGrams: 0)]
        let summary = SliceSummary(
            seconds: (300 + volume * 0.4 * solid * 0.2 / layer).rounded(), grams: filaments.map(\.grams).reduce(0, +), metres: metres, layers: Int((Self.size(from: Self.numbers(in: code()))[2] / layer).rounded()),
            presets: SlicePresets(machine: "Bambu Lab P2S 0.4 nozzle", process: "0.20mm Standard @BBL P2S", plate: "Textured PEI Plate"),
            filaments: filaments, supports: supports, filamentChanges: several ? 2 : 0, wastedGrams: several ? 2 : 0, changeSeconds: several ? 200 : 0, bodies: bodies, copies: request.copies, quality: offer?.quality, others: others.isEmpty ? nil : others)
        return SliceResult(summary: summary, file: file)
    }

    /// The layers of the box it last sliced, as many times as it was asked for.
    public func layers(of printFile: URL) async throws -> PrintLayers {
        calls.append("layers")
        if layersPause > .zero { try await Task.sleep(for: layersPause) }
        if let layersError { throw EngineError.requestFailed(message: layersError) }
        guard let last = sliceRequests.last, FileManager.default.fileExists(atPath: printFile.path) else {
            throw EngineError.requestFailed(message: "The sliced file could not be read.")
        }
        let size = Self.size(from: Self.numbers(in: code()))
        let places = try await place(copies: last.copies, size: size, filaments: 1).offsets
        return LayerFixtures.box(size: size, copies: places, topFrom: isColoured ? size[2] * 0.8 : nil, supportsTo: supports() == .off ? nil : size[2] / 2)
    }

    public func help(for name: String) async throws -> String {
        calls.append("help")
        return "Help on \(name): the fake engine has no build123d to ask."
    }

    public func shutdown() async {}

    // MARK: reading the code

    struct Number {
        var name: String
        var value: Double
        var line: Int
    }

    private func code() -> String {
        (try? String(contentsOf: design.script, encoding: .utf8)) ?? ""
    }

    private func settings() -> PrinterSettings? {
        let toml = try? String(contentsOf: design.workingFolder.appending(component: "printer.toml"), encoding: .utf8)
        return toml.flatMap(PrinterSettings.init(toml:))
    }

    private func supports() -> Supports { settings()?.supports ?? .off }

    /// Which filament each body is in, worked out as the toolkit does it.
    private func colours() -> (bodies: [DesignBody], filaments: [ProjectFilament]) {
        let settings = settings(), usual = settings?.filament ?? "Bambu PLA Basic"
        guard isColoured || code().contains(Self.coloursMarker) else { return ([], [ProjectFilament(slot: 1, name: usual, colour: settings?.colour)]) }
        var filaments: [ProjectFilament] = []
        let bodies = [("block", "#FFFFFF"), ("lid", "#FF0000")].map { label, designs in
            let choice = settings?.bodies[label], name = choice?.filament ?? usual, colour = choice?.colour ?? designs
            if !filaments.contains(where: { $0.name == name && $0.colour == colour }) {
                filaments.append(ProjectFilament(slot: filaments.count + 1, name: name, colour: colour))
            }
            let slot = filaments.first { $0.name == name && $0.colour == colour }!.slot
            return DesignBody(label: label, colour: colour, designColour: designs, slot: slot)
        }
        return (bodies, filaments)
    }

    /// The lid goes through the top 2 mm, beside the block, so each of its layers takes a change.
    private static func cost(_ size: [Double], _ bodies: [DesignBody], _ filaments: [ProjectFilament]) -> ColourCost? {
        guard let block = bodies.first, let lid = bodies.last, bodies.count > 1 else { return nil }
        let changes = filaments.count > 1 ? 10 : 0, height = size[2]
        return ColourCost(
            changes: changes, minutes: Double(changes) * 1.5, grams: Double(changes) * 0.5, main: block.label,
            bodies: [.init(label: block.label, layers: Int((height / 0.2).rounded()), low: 0, high: height, changes: 0),
                     .init(label: lid.label, layers: 10, low: height - 2, high: height, changes: changes)])
    }

    private static func box(_ size: [Double], _ bodies: [DesignBody]) -> ViewportMesh {
        MeshFixtures.box(size: size, bodies: bodies.map { .init(label: $0.label, colour: $0.colour) })
    }

    private func setNumber(_ name: String, to value: Double) async throws {
        try await apply(overrides: [name: .number(value)])
        calls.removeLast()
    }

    private func failure(for values: [Number]) -> BuildFailure? {
        for value in values where valuesThatDoNotBuild[value.name] == value.value {
            return BuildFailure(message: "ValueError: \(value.name) = \(Self.text(value.value)) leaves no solid")
        }
        return nil
    }

    /// `NAME = 12.5` at the start of a line, upper-case names only: the parameters convention.
    static func numbers(in code: String) -> [Number] {
        var result: [Number] = []
        for (index, line) in code.components(separatedBy: "\n").enumerated() {
            guard let match = line.wholeMatch(of: /([A-Z][A-Z0-9_]*) = (-?[0-9]+(?:\.[0-9]+)?)\s*(?:#.*)?/),
                  let value = Double(match.2), !result.contains(where: { $0.name == match.1 }) else { continue }
            result.append(Number(name: String(match.1), value: value, line: index + 1))
        }
        return result
    }

    static func size(from values: [Number]) -> [Double] {
        values.count >= 3 ? values.prefix(3).map(\.value) : defaultSize
    }

    static func text(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}
