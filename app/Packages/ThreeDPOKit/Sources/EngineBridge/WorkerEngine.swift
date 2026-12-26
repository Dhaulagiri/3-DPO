import Core
import Foundation

/// The geometry engine for one design, over two warm Python workers: one builds and measures, and
/// one slices, so that a slice that takes minutes does not hold up a slider. The first runs the
/// design's code, and always does so inside `WorkerSandbox`.
///
/// A third, `threedpo.layers`, runs only while the layers of a print are read.
///
/// Workers start when first needed, or with `warmUp()`, and start again if they die. A request
/// that was in progress when its worker died throws `EngineError.workerStopped`, and the next one
/// works. Cancelling a slice stops the slicer.
public actor WorkerEngine: Engine {
    public nonisolated let design: DesignLocation

    /// What `describeFace`, `describeSpot` and `resolve` refer to: enough to build it again in a new worker.
    private struct LastBuild {
        var overrides: [String: ParameterValue]
        var code: Data?
        var launch: Int
    }

    private let configuration: EngineConfiguration
    let builder: WorkerClient
    let slicer: WorkerClient
    /// Where the workers leave viewport meshes for the app to pick up. Not in the design's folder,
    /// which is the agent's.
    private let exchangeFolder: URL
    private var lastBuild: LastBuild?
    /// Those that are reading layers now, to be stopped when the design is closed.
    private var readers: [WorkerClient] = []

    public init(design: DesignLocation, configuration: EngineConfiguration = .standard()) {
        self.init(design: design, configuration: configuration, builderRole: .designs(WorkerSandbox()))
    }

    /// For tests, which may ask for a builder outside the sandbox.
    init(design: DesignLocation, configuration: EngineConfiguration, builderRole: WorkerClient.Role) {
        self.design = design
        self.configuration = configuration
        let exchange = FileManager.default.temporaryDirectory.appending(component: "3dpo-engine-\(UUID().uuidString)")
        exchangeFolder = exchange
        builder = WorkerClient(role: builderRole, design: design, configuration: configuration, scratch: exchange)
        slicer = WorkerClient(role: .slicing, design: design, configuration: configuration, scratch: exchange, stopsWhenCancelled: true)
    }

    deinit { try? FileManager.default.removeItem(at: exchangeFolder) }

    /// Starts both workers, which takes a few seconds, so that the first build and the first slice
    /// are quick. The working folder must exist.
    public func warmUp() async throws {
        try await builder.start()
        try await slicer.start()
    }

    // MARK: building

    public func liveRebuild(overrides: [String: ParameterValue]) async throws -> LiveRebuild {
        do {
            return .built(try await live(overrides))
        } catch {
            return .doesNotBuild(try buildFailure(error))
        }
    }

    public func fullBuild(_ options: BuildOptions) async throws -> FullBuild {
        let code = try? Data(contentsOf: design.script)
        do {
            let (reply, mesh) = try await building { file in
                var fields: [String: JSONValue] = [
                    "mesh_out": .string(file.path), "render": .bool(options.renderPreview), "tweaked": .bool(options.tweaked),
                ]
                if let project = options.designersProject { fields["project"] = .string(project.path) }
                return try await builder.request(
                    .full, designFields(fields),
                    limit: configuration.timeLimits.build, as: FullReply.self)
            }
            lastBuild = LastBuild(overrides: [:], code: code, launch: reply.launch)
            return .built(reply.value.report(mesh: mesh, folder: design.outputFolder))
        } catch {
            return .failed(try buildFailure(error))
        }
    }

    public func parameters() async throws -> ParameterList {
        let reply = try await request(.params, ["design": .string(design.script.path)], limit: configuration.timeLimits.quick, as: ParametersReply.self)
        do {
            return try reply.list()
        } catch {
            throw EngineError.invalidReply("params: a parameter is not what the protocol says")
        }
    }

    public func apply(overrides: [String: ParameterValue]) async throws {
        _ = try await request(
            .apply, ["design": .string(design.script.path), "overrides": Self.json(overrides)],
            limit: configuration.timeLimits.quick, as: EmptyReply.self)
    }

    // MARK: pointing at geometry

    public func describeFace(_ pick: FacePick) async throws -> FaceReference {
        try await describe(Self.fields(of: pick)).reference
    }

    public func describeSpot(_ pick: FacePick) async throws -> SpotReference? {
        try await describe(Self.fields(of: pick).merging(["spot": true]) { $1 }).spotReference
    }

    private func describe(_ fields: [String: JSONValue]) async throws -> DescribeReply {
        try await recallLastBuild()
        return try await request(.describe, fields, limit: configuration.timeLimits.quick, as: DescribeReply.self)
    }

    private static func fields(of pick: FacePick) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["face": .number(Double(pick.face))]
        fields["point"] = pick.point.map(json)
        fields["normal"] = pick.normal.map(json)
        return fields
    }

    public func resolve(_ signature: FaceSignature) async throws -> Int? {
        try await recallLastBuild()
        return try await request(
            .resolve, ["signature": ["type": .string(signature.type), "vec": Self.json(signature.vector)]],
            limit: configuration.timeLimits.quick, as: ResolveReply.self).face
    }

    // MARK: model files

    /// The sandboxed worker cannot read a file from elsewhere, so it is given a copy, in a folder
    /// that whoever asks removes again.
    private func copy(of file: URL) throws -> URL {
        let folder = exchangeFolder.appending(component: "copy-\(UUID().uuidString)")
        let copy = folder.appending(component: file.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file.resolvingSymlinksInPath(), to: copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw EngineError.requestFailed(message: "The file could not be read: \(abbreviatingHome(error.localizedDescription))")
        }
        return copy
    }

    public func importMesh(from file: URL, plate: Int?) async throws -> MeshImport {
        let copy = try copy(of: file)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        var fields = designFields(["source": .string(copy.path)])
        fields["plate"] = plate.map { .number(Double($0)) }
        return try await request(.importMesh, fields, limit: configuration.timeLimits.build, as: ImportReply.self).result
    }

    public func meshOperation(_ operation: MeshOperation) async throws -> MeshOperationResult {
        let limit = configuration.timeLimits.build
        let script = JSONValue.string(design.script.path)
        let name: WorkerOperation
        let fields: [String: JSONValue]
        switch operation {
        case .measure:
            return try await request(.measure, ["design": script], limit: limit, as: MeasureReply.self).result
        case .scale(.factor(let factor)):
            (name, fields) = (.scale, ["design": script, "factor": .number(factor)])
        case .scale(.longestSide(let length)):
            (name, fields) = (.scale, ["design": script, "longest_mm": .number(length)])
        case .scale(.side(let side, let length)):
            (name, fields) = (.scale, ["design": script, "side": .string(side.rawValue), "length_mm": .number(length)])
        case .addBase(let thickness, let margin):
            (name, fields) = (.addBase, ["design": script, "thickness": .number(thickness), "margin": .number(margin)])
        case .fitTo(let opening, let clearance):
            (name, fields) = (.fitTo, ["design": script, "opening": .number(Double(opening)), "clearance": .number(clearance)])
        }
        let reply = try await request(name, fields, limit: limit, as: MeshChangeReply.self)
        return MeshOperationResult(summary: reply.summary, changedDesign: reply.changed)
    }

    // MARK: pictures

    public func trace(_ request: TraceRequest) async throws -> TraceResult {
        var fields = designFields(["picture": .string(request.picture), "invert": .bool(request.invert), "transparency": .string(request.transparency.rawValue)])
        switch request.size {
        case .width(let width): fields["width"] = .number(width)
        case .height(let height): fields["height"] = .number(height)
        }
        fields["threshold"] = request.threshold.map(JSONValue.number)
        let reply = try await self.request(.trace, fields, limit: configuration.timeLimits.build, as: TraceReply.self)
        return TraceResult(file: reply.file, summary: reply.summary)
    }

    // MARK: fit test pieces

    public func fitTest(around: Double?) async throws -> FitTestBuild {
        do {
            let (reply, mesh) = try await building { file in
                var fields = designFields(["mesh_out": .string(file.path)])
                fields["around"] = around.map(JSONValue.number)
                return try await builder.request(.fitTest, fields, limit: configuration.timeLimits.build, as: FitTestReply.self)
            }
            return reply.value.build(mesh: mesh, folder: design.outputFolder.appending(component: "fit-test"))
        } catch {
            throw try engineError(error)
        }
    }

    // MARK: pieces

    public func split(cuts: [SplitCut]?, pegs: PegFit) async throws -> SplitLayout {
        var fields = designFields(["fit": .string(pegs.rawValue)])
        fields["cuts"] = cuts.map { .array($0.map { .object(["axis": .string($0.axis.rawValue), "at": .number($0.at)]) }) }
        let reply = try await request(.split, fields, limit: configuration.timeLimits.build, as: SplitReply.self)
        // As with a build's own files, only names the app knows are looked for in the design's folder.
        let folder = design.outputFolder.appending(component: "split")
        return try reply.layout { name in
            do {
                return try ViewportMesh(contentsOf: folder.appending(component: "\(name).\(ViewportMesh.fileExtension)"))
            } catch {
                throw EngineError.invalidReply("the 3D view of a piece could not be read: \(error)")
            }
        }
    }

    // MARK: slicing, help, the end

    public func place(copies: Int, size: [Double], filaments: Int) async throws -> CopyPlacement {
        let fields = designFields(["copies": .number(Double(copies)), "size": Self.json(size), "filaments": .number(Double(filaments))])
        return try await request(.place, fields, limit: configuration.timeLimits.quick, as: PlaceReply.self).placement
    }

    public func place(_ title: String, copies: Int, size: [Double], filaments: [ProjectFilament], with others: [PlacedWith]) async throws -> BedPlacement {
        func json(_ filaments: [ProjectFilament]) -> JSONValue {
            .array(filaments.map { .object(["name": .string($0.name), "colour": $0.colour.map(JSONValue.string) ?? .null]) })
        }
        let fields = designFields([
            "title": .string(title), "copies": .number(Double(copies)), "size": Self.json(size), "filaments": json(filaments),
            "with": .array(others.map {
                .object(["name": .string($0.name), "size": Self.json($0.size), "copies": .number(Double($0.copies)), "filaments": json($0.filaments)])
            }),
        ])
        return try await request(.place, fields, limit: configuration.timeLimits.quick, as: PlaceTogetherReply.self).placement
    }

    /// Slices `out/part.stl` as it is on disk, a project, or the fit test piece. Finish the full build first: a build
    /// that runs meanwhile rewrites the file being sliced.
    public func slice(_ request: SliceRequest) async throws -> SliceResult {
        var fields = designFields([:])
        if case .project(let file) = request.source {
            fields["project"] = .string(file.path)
            fields["plate"] = .number(Double(request.plate ?? 1))
            fields["filaments"] = .object(
                Dictionary(uniqueKeysWithValues: request.filamentForSlot.map { (String($0.key), .string($0.value)) }))
            fields["colours"] = .object(
                Dictionary(uniqueKeysWithValues: request.colourForSlot.map { (String($0.key), .string($0.value)) }))
        }
        if request.source == .fitTest { fields["fit_test"] = true }
        if case .bed(let bed) = request.source { fields["bed"] = .number(Double(bed)) }
        if request.copies > 1 { fields["copies"] = .number(Double(request.copies)) }
        if !request.others.isEmpty {
            fields["with"] = .array(request.others.map { .object(["folder": .string($0.folder.path), "copies": .number(Double($0.copies))]) })
            fields["title"] = request.title.map(JSONValue.string)
        }
        do {
            return try await slicer.request(.slice, fields, limit: configuration.timeLimits.slice, as: SliceReply.self).value.result
        } catch let reply as WorkerClient.ErrorReply where reply.kind == nil || reply.kind == "slice" {
            _ = try configuration.locate(.bambuStudio)
            throw EngineError.sliceFailed(message: reply.message)
        } catch let timeout as WorkerClient.TimedOut {
            throw EngineError.sliceFailed(message: "The slice did not finish within \(WorkerClient.text(timeout.limit)).")
        } catch {
            throw try engineError(error)
        }
    }

    /// In a process of its own, which starts at once and gives back what a large print takes to read.
    public func layers(of printFile: URL) async throws -> PrintLayers {
        let copy = try copy(of: printFile), folder = copy.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sandbox: WorkerSandbox? = if case .designs(let sandbox) = builder.role { sandbox } else { nil }
        let reader = WorkerClient(role: .layers(sandbox), design: design, configuration: configuration, scratch: exchangeFolder, stopsWhenCancelled: true)
        readers.append(reader)
        let out = folder.appending(component: "layers.\(PrintLayers.fileExtension)")
        let outcome: Result<PrintLayers, any Error>
        do {
            _ = try await reader.request(
                .layers, ["file": .string(copy.path), "out": .string(out.path)], limit: configuration.timeLimits.layers, as: EmptyReply.self)
            outcome = .success(try PrintLayers(contentsOf: out))
        } catch let error as PrintLayers.FormatError {
            outcome = .failure(EngineError.invalidReply("the layers could not be read: \(error)"))
        } catch let reply as WorkerClient.ErrorReply {
            outcome = .failure(EngineError.requestFailed(message: reply.message))
        } catch let timeout as WorkerClient.TimedOut {
            outcome = .failure(EngineError.requestFailed(message: "The layers could not be read within \(WorkerClient.text(timeout.limit))."))
        } catch {
            outcome = .failure(error)
        }
        readers.removeAll { $0 === reader }
        await reader.shutDown()
        return try outcome.get()
    }

    public func help(for name: String) async throws -> String {
        try await request(.help, ["name": .string(name)], limit: configuration.timeLimits.quick, as: HelpReply.self).text
    }

    public func shutdown() async {
        async let builderStopped: Void = builder.shutDown()
        async let slicerStopped: Void = slicer.shutDown()
        _ = await (builderStopped, slicerStopped)
        for reader in readers { await reader.shutDown() }
        try? FileManager.default.removeItem(at: exchangeFolder)
    }

    // MARK: inside

    private func live(_ overrides: [String: ParameterValue]) async throws -> LiveMesh {
        let code = try? Data(contentsOf: design.script)
        let (reply, mesh) = try await building { file in
            try await builder.request(
                .live, ["design": .string(design.script.path), "overrides": Self.json(overrides), "mesh_out": .string(file.path)],
                limit: configuration.timeLimits.live, as: LiveReply.self)
        }
        lastBuild = LastBuild(overrides: overrides, code: code, launch: reply.launch)
        return LiveMesh(mesh: mesh, size: reply.value.size, seconds: reply.value.seconds.total,
                        bodies: reply.value.bodies ?? [], filaments: reply.value.filaments ?? [], colourCost: reply.value.colour_cost)
    }

    /// Runs a build that writes a viewport mesh, and reads the mesh.
    private func building<Value>(
        _ build: (URL) async throws -> WorkerClient.Reply<Value>
    ) async throws -> (WorkerClient.Reply<Value>, ViewportMesh) {
        try FileManager.default.createDirectory(at: exchangeFolder, withIntermediateDirectories: true)
        let file = exchangeFolder.appending(component: "\(UUID().uuidString).\(ViewportMesh.fileExtension)")
        defer { try? FileManager.default.removeItem(at: file) }
        let reply = try await build(file)
        do {
            return (reply, try ViewportMesh(contentsOf: file))
        } catch {
            throw EngineError.invalidReply("the viewport mesh could not be read: \(error)")
        }
    }

    /// Makes sure the worker holds the last build. A worker that has been restarted since does not,
    /// so it builds it again; that is only the same part if the code has not changed.
    private func recallLastBuild() async throws {
        guard let lastBuild else { throw EngineError.requestFailed(message: "Nothing has been built yet.") }
        guard try await builder.start() != lastBuild.launch else { return }
        guard lastBuild.code == (try? Data(contentsOf: design.script)) else {
            throw EngineError.requestFailed(message: "The code has changed since the part was built. Build it again first.")
        }
        do {
            _ = try await live(lastBuild.overrides)
        } catch {
            throw try engineError(error)
        }
    }

    private func request<Value: Decodable & Sendable>(
        _ operation: WorkerOperation, _ fields: [String: JSONValue], limit: Duration, as: Value.Type
    ) async throws -> Value {
        do {
            return try await builder.request(operation, fields, limit: limit, as: Value.self).value
        } catch {
            throw try engineError(error)
        }
    }

    /// The reason a design did not build, if that is what the error says. Throws anything else.
    private func buildFailure(_ error: any Error) throws -> BuildFailure {
        switch error {
        case let reply as WorkerClient.ErrorReply where reply.kind == nil || reply.kind == "build":
            return BuildFailure(message: reply.message, trace: reply.trace.map(abbreviatingHome))
        case let timeout as WorkerClient.TimedOut:
            return BuildFailure(message: "The design did not finish building within \(WorkerClient.text(timeout.limit)), so it was stopped.")
        default:
            throw try engineError(error)
        }
    }

    /// An error in the terms of the `Engine` protocol. Cancellation passes through.
    private func engineError(_ error: any Error) throws -> EngineError {
        switch error {
        case let reply as WorkerClient.ErrorReply:
            // The toolkit reads the printer's size and presets out of Bambu Studio, so without it
            // more than slicing fails, and the worker's own message would not say why.
            if reply.kind == "internal" { _ = try configuration.locate(.bambuStudio) }
            return .requestFailed(message: reply.message)
        case let timeout as WorkerClient.TimedOut:
            return .requestFailed(message: "The geometry engine did not answer within \(WorkerClient.text(timeout.limit)).")
        case let error as EngineError:
            return error
        default:
            throw error
        }
    }

    private func designFields(_ fields: [String: JSONValue]) -> [String: JSONValue] {
        fields.merging(["workdir": .string(design.workingFolder.path), "name": .string(design.name)]) { given, _ in given }
    }

    private static func json(_ values: [Double]) -> JSONValue { .array(values.map { .number($0) }) }

    private static func json(_ overrides: [String: ParameterValue]) -> JSONValue {
        .object(overrides.mapValues { value in
            switch value {
            case .number(let number): .number(number)
            case .flag(let flag): .bool(flag)
            case .text(let text): .string(text)
            case .tuple(let numbers): json(numbers)
            }
        })
    }
}
