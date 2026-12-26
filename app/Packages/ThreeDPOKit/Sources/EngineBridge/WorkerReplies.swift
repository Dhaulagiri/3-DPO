import Core
import Foundation

// The replies in docs/worker-protocol.md, as they are on the wire, and how each becomes a Core
// type. Fields the app does not use are left out.

struct EmptyReply: Decodable, Sendable {}

struct LiveReply: Decodable, Sendable {
    struct Seconds: Decodable, Sendable { var total: Double }
    var size: [Double]
    var seconds: Seconds
    var bodies: [DesignBody]?
    var filaments: [ProjectFilament]?
    var colour_cost: ColourCost?
}

struct FullReply: Decodable, Sendable {
    var size: [Double]
    var volume_mm3: Double
    var triangles: Int
    var checks: [Check]
    var stl: String
    var step: String?
    var preview: String?
    /// The prototype's worker does not work this out.
    var param_faces: [ParameterEffect]?
    /// Nor this.
    var face_list: [NamedFace]?
    /// Nor these.
    var bodies: [DesignBody]?
    var filaments: [ProjectFilament]?
    var colour_cost: ColourCost?
    var qualities: [QualityOffer]?

    /// The design's code runs in the worker and could forge this reply, so the paths in it are
    /// not followed: only the names of the files it says it made, in the design's own `folder`.
    func report(mesh: ViewportMesh, folder: URL) -> BuildReport {
        func file(_ path: String) -> URL { folder.appending(component: URL(filePath: path).lastPathComponent) }
        return BuildReport(
            size: size, volume: volume_mm3, triangles: triangles, checks: checks, mesh: mesh, stl: file(stl),
            step: step.map(file), preview: preview.map(file), parameterEffects: param_faces ?? [], faces: face_list ?? [],
            bodies: bodies ?? [], filaments: filaments ?? [], colourCost: colour_cost, qualities: qualities ?? [])
    }
}

struct ParametersReply: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        var name: String
        var value: ParameterValue
        var kind: ParameterKind
        var unit: String?
        var range: [Double]?
        var hint: String?
        var group: String?
        var line: Int
        var derived: Bool?
        var `internal`: Bool?

        var parameter: Parameter {
            var limits: ClosedRange<Double>?
            if let range, range.count == 2, range[0] <= range[1] { limits = range[0]...range[1] }
            return Parameter(name: name, value: value, kind: kind, unit: unit, range: limits, hint: hint, group: group, line: line)
        }
    }

    /// Entries whose value the app has no type for are derived ones, so each is read on its own.
    var params: [JSONValue]
    var parametric_expect: Bool

    func list() throws -> ParameterList {
        let editable = params.filter { $0["derived"]?.boolValue != true && $0["internal"]?.boolValue != true }
        let parameters = try editable.map { try JSONDecoder().decode(Entry.self, from: $0.data()).parameter }
        return ParameterList(parameters: parameters, expectationFollowsParameters: parametric_expect)
    }
}

struct Signature: Decodable, Sendable {
    var type: String
    var vec: [Double]
}

struct DescribeReply: Decodable, Sendable {
    struct Spot: Decodable, Sendable {
        var point: [Double]
        var normal: [Double]?
        var text: String
    }

    var label: String
    var text: String
    var signature: Signature
    var body: DesignBody?
    /// Only when it was asked for, and the point is on the face.
    var spot: Spot?

    var spotReference: SpotReference? {
        spot.map {
            SpotReference(label: label, description: $0.text, point: $0.point, normal: $0.normal,
                          signature: FaceSignature(type: signature.type, vector: signature.vec))
        }
    }

    var reference: FaceReference {
        FaceReference(
            label: label, description: text, signature: FaceSignature(type: signature.type, vector: signature.vec), body: body?.label)
    }
}

struct ResolveReply: Decodable, Sendable {
    var face: Int?
}

struct HelpReply: Decodable, Sendable {
    var text: String
}

struct ImportReply: Decodable, Sendable {
    struct Repair: Decodable, Sendable {
        var volume_change_pct: Double
        var accepted: Bool
    }

    struct Attribution: Decodable, Sendable {
        var title: String?
        var designer: String?
        var profile_author: String?
        var licence: String?
        var design_model_id: String?
        var design_profile_id: String?
    }

    var triangles: Int
    var size: [Double]
    var volume_mm3: Double
    var bodies: Int
    var repair: Repair?
    var attribution: Attribution?
    var description: String?
    var project: ProjectInfo?
    var plate: Int?
    var scaled_to_fit_percent: Double?

    var result: MeshImport {
        MeshImport(
            triangles: triangles, size: size, volume: volume_mm3, bodies: bodies,
            repair: repair.map { MeshRepair(volumeChangePercent: $0.volume_change_pct, accepted: $0.accepted) },
            attribution: attribution.map {
                SourceAttribution(
                    title: $0.title, designer: $0.designer, profileAuthor: $0.profile_author, licence: $0.licence,
                    fileIDs: SourceFileIDs(designModelID: $0.design_model_id, designProfileID: $0.design_profile_id))
            },
            descriptionText: description, project: project, plate: plate, scaledToFitPercent: scaled_to_fit_percent)
    }
}

struct MeasureReply: Decodable, Sendable {
    var size: [Double]
    var volume_mm3: Double
    var triangles: Int
    var bodies: Int
    var flat_bottom_area_mm2: Double
    var openings: [CircularOpening]

    var result: MeshOperationResult {
        // As the toolkit writes sizes, whatever the user's locale: the agent reads this, and so does `DisplayUnits`.
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)).grouping(.never)
            .locale(Locale(identifier: "en_US_POSIX"))
        let sides = size.map { $0.formatted(style) }
        return MeshOperationResult(
            summary: "Measured the part: \(sides.joined(separator: " x ")) mm.", changedDesign: false,
            measurement: MeshMeasurement(
                size: size, volume: volume_mm3, triangles: triangles, bodies: bodies,
                flatBottomArea: flat_bottom_area_mm2, openings: openings))
    }
}

struct TraceReply: Decodable, Sendable {
    var file: String
    var summary: String
}

struct FitTestReply: Decodable, Sendable {
    var parameter: String
    var clearances: [Double]
    var how: String
    var size: [Double]
    var checks: [Check]
    var preview: String?

    /// As in `FullReply.report`, only the preview's name is taken from the reply.
    func build(mesh: ViewportMesh, folder: URL) -> FitTestBuild {
        FitTestBuild(parameter: parameter, clearances: clearances, how: how, size: size, checks: checks, mesh: mesh,
                     preview: preview.map { folder.appending(component: URL(filePath: $0).lastPathComponent) })
    }
}

struct SplitReply: Decodable, Sendable {
    struct Piece: Decodable, Sendable {
        var number: Int
        var name: String
        var size: [Double]
        var volume_mm3: Double
        var turned: Bool
        var bed: Int
        var place: [Float]
        var checks: [Check]
        var bodies: [DesignBody]
    }

    struct Peg: Decodable, Sendable {
        var across: Double
        var bed: Int
        var places: [[Float]]
        var bodies: [DesignBody]
    }

    struct Joint: Decodable, Sendable {
        var pieces: [Int]
        var pegs: [Double]
    }

    var cuts: [SplitCut]
    var bounds: [[Double]]
    var clearance: Double
    var pieces: [Piece]
    var pegs: [Peg]
    var joints: [Joint]
    var beds: Int
    var problem: String
    var notes: [String]

    /// The design's code runs in the worker and could forge this reply, so what the app counts on is
    /// looked at first.
    ///
    /// - Parameter mesh: Reads one of the meshes the toolkit left, by its name.
    func layout(mesh: (String) throws -> ViewportMesh) throws -> SplitLayout {
        let isWhole = SplitChoice(cuts: cuts).isPossible && bounds.count == 2 && bounds.allSatisfy { $0.count == 3 }
            && (1...SplitChoice.mostPieces).contains(pieces.count) && pieces.map(\.number) == Array(1...pieces.count) && pegs.count <= SplitChoice.mostPieces
            && (1...SplitChoice.mostPieces).contains(beds) && (pieces.map(\.bed) + pegs.map(\.bed)).allSatisfy { (1...beds).contains($0) }
            && pieces.allSatisfy { $0.size.count == 3 && $0.place.count == 2 } && pegs.allSatisfy { $0.places.allSatisfy { $0.count == 2 } }
            && joints.allSatisfy { $0.pieces.count == 2 }
        guard isWhole else { throw EngineError.invalidReply("split: the pieces are not what the protocol says") }
        func colours(_ bodies: [DesignBody]) -> [String?] { bodies.isEmpty ? [nil] : bodies.map(\.colour) }
        return SplitLayout(
            cuts: cuts, low: bounds[0], high: bounds[1], clearance: clearance,
            pieces: try pieces.map {
                SplitLayout.Piece(
                    number: $0.number, name: $0.name, size: $0.size, volume: $0.volume_mm3, turned: $0.turned, bed: $0.bed, place: SIMD2($0.place[0], $0.place[1]),
                    checks: $0.checks, mesh: try mesh("piece-\($0.number)"), colours: colours($0.bodies))
            },
            pegs: try pegs.enumerated().map { index, peg in
                SplitLayout.Peg(across: peg.across, bed: peg.bed, places: peg.places.map { SIMD2($0[0], $0[1]) }, mesh: try mesh("peg-\(index + 1)"), colours: colours(peg.bodies))
            },
            joints: joints.map { SplitLayout.Joint(pieces: $0.pieces, pegs: $0.pegs) }, beds: beds, problem: problem.isEmpty ? nil : problem, notes: notes,
            bands: try cuts.indices.map { try mesh("cut-\($0 + 1)") })
    }
}

struct MeshChangeReply: Decodable, Sendable {
    var summary: String
    var changed: Bool
}

struct PlaceReply: Decodable, Sendable {
    var fits: Int
    var offsets: [[Float]]

    var placement: CopyPlacement {
        CopyPlacement(fits: fits, offsets: offsets.compactMap { $0.count == 2 ? SIMD2($0[0], $0[1]) : nil })
    }
}

struct PlaceTogetherReply: Decodable, Sendable {
    var fits: Int
    var offsets: [[Float]]
    var with: [PlaceReply]
    var problem: String

    var placement: BedPlacement {
        BedPlacement(own: PlaceReply(fits: fits, offsets: offsets).placement, others: with.map(\.placement), problem: problem.isEmpty ? nil : problem)
    }
}

struct SliceReply: Decodable, Sendable {
    var file: String
    var seconds: Double
    var grams: Double
    var metres: Double
    var layers: Int
    var machine: String
    var process: String
    var plate: String
    var warning: String
    var filaments: [FilamentUsage]
    var supports: Supports
    var filament_changes: Int?
    var wasted_grams: Double?
    var change_seconds: Double?
    var bodies: [DesignBody]?
    var copies: Int?
    var quality: PrintQuality?
    var with: [PrintedOther]?

    var result: SliceResult {
        SliceResult(
            summary: SliceSummary(
                seconds: seconds, grams: grams, metres: metres, layers: layers,
                presets: SlicePresets(machine: machine, process: process, plate: plate),
                warning: abbreviatingHome(warning), filaments: filaments, supports: supports,
                filamentChanges: filament_changes, wastedGrams: wasted_grams, changeSeconds: change_seconds, bodies: bodies, copies: copies, quality: quality, others: with.flatMap { $0.isEmpty ? nil : $0 }),
            file: URL(filePath: file))
    }
}
