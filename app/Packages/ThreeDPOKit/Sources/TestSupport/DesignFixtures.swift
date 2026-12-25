import Core
import Foundation

/// Filled-in `DesignState` values for rendering views off screen. Ids and dates are fixed, so
/// the same fixture always gives the same picture.
@MainActor
public enum DesignFixtures {
    /// A new document before the first prompt.
    public static func empty() -> DesignState {
        DesignState(printer: printer)
    }

    /// The parts tray after three iterations: an agent turn, a parameter change and a follow-up.
    public static func tray() -> DesignState {
        let size: [Double] = [100, 60, 25]
        let ids = (1...3).map { UUID(uuidString: "00000000-0000-4000-8000-00000000000\($0)")! }
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        func metrics(_ slice: SliceSummary) -> IterationMetrics {
            IterationMetrics(size: size, volume: 31_400, triangles: 1_284, checks: passingChecks, slice: slice)
        }
        let iterations = [
            Iteration(id: ids[0], kind: .agent, agent: .claude, date: start,
                      summary: "A small-parts tray, 100 x 60 x 25 mm, with three compartments.", codeHash: "a1",
                      parameters: ["WALL": .number(1.6)], metrics: metrics(slice(minutes: 47, grams: 34.8)), turn: 0),
            Iteration(id: ids[1], parent: ids[0], kind: .tweak, date: start.addingTimeInterval(95),
                      summary: "WALL 1.6 → 2", codeHash: "b2",
                      parameters: ["WALL": .number(2)], metrics: metrics(slice(minutes: 49, grams: 36.2))),
            Iteration(id: ids[2], parent: ids[1], kind: .agent, agent: .claude, date: start.addingTimeInterval(240),
                      summary: "Round the inside corners of the compartments.", codeHash: "c3",
                      parameters: ["WALL": .number(2)], metrics: metrics(slice(minutes: 49, grams: 36.2)), turn: 4),
        ]
        var number = 0
        func item(_ kind: TranscriptItem.Kind) -> TranscriptItem {
            number += 1
            return TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000\(String(format: "%02d", number))")!,
                                  date: start.addingTimeInterval(Double(number) * 20), kind)
        }
        let transcript = [
            item(.user(text: "A small-parts tray, 100 x 60 x 25 mm, with three compartments.", selection: nil, attachments: [])),
            item(.assistant(text: "I'll make an open tray with two dividers, giving three equal compartments.")),
            item(.activity(ToolActivity(toolID: "t1", tool: "Write", running: "Writing the design", done: "Wrote the design", state: .ok))),
            item(.activity(ToolActivity(toolID: "t2", tool: "mcp__3dpo__3dpo_build", running: "Building the part", done: "Built the part", state: .ok))),
            item(.assistant(text: "The tray is 100 × 60 × 25 mm with 1.6 mm walls. Every check passes.")),
            item(.iteration(ids[0])),
            item(.note("You changed WALL 1.6 → 2.")),
            item(.iteration(ids[1])),
            item(.user(text: "Round the inside corners of the compartments.", selection: nil, attachments: [])),
            item(.permission(PermissionCard(id: "p1", tool: "Bash", summary: "ls designs/tray/out", state: .allowed))),
            item(.assistant(text: "Done: each compartment now has a 3 mm radius in its corners.")),
            item(.iteration(ids[2])),
        ]
        return DesignState(
            title: "Parts Tray",
            iterations: iterations,
            head: ids[2],
            transcript: transcript,
            agent: .claude,
            agentModel: "claude",
            mesh: MeshFixtures.box(size: size),
            size: size,
            parameters: trayParameters,
            checks: passingChecks,
            sliceSummary: slice(minutes: 49, grams: 36.2),
            sliceIsCurrent: true,
            printer: printer,
            activity: Activity(.idle, "Sliced", figures: slice(minutes: 49, grams: 36.2)))
    }

    /// The tray with its top face selected.
    public static func trayWithSelection() -> DesignState {
        let state = tray()
        state.selection = Selection(
            reference: FaceReference(label: "Flat face facing up", description: "A flat face facing +Z at z = 25 mm.",
                                     signature: FaceSignature(type: "plane", vector: [0, 0, 25, 0, 0, 1, 6000])),
            face: 5)
        return state
    }

    /// The tray with its faces named, as every real part's are, in the toolkit's words.
    public static func trayWithFaces() -> DesignState {
        let state = trayWithSelection()
        let words = [("-X", "(-50.0, 0.0, 12.5)", 1500), ("+X", "(50.0, 0.0, 12.5)", 1500), ("-Y", "(0.0, -30.0, 12.5)", 2500),
                     ("+Y", "(0.0, 30.0, 12.5)", 2500), ("-Z", "(0.0, 0.0, 0.0)", 6000), ("+Z", "(0.0, 0.0, 25.0)", 6000)]
        state.faces = words.map { NamedFace(label: "Flat face facing \($0)", place: "centre of area \($1) mm; area \($2).0 mm2") }
        return state
    }

    /// A name tag in three colours after one turn, with the figures of a real slice of one.
    public static func nameTag() -> DesignState {
        let size: [Double] = [60, 24, 3]
        let id = UUID(uuidString: "00000000-0000-4000-8000-0000000000b1")!
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        return DesignState(
            title: "Name Tag",
            iterations: [Iteration(id: id, kind: .agent, agent: .claude, date: date, summary: "A name tag for Ada, with an orange rim.", codeHash: "e5",
                                   metrics: IterationMetrics(size: size, volume: 4320, triangles: 12, checks: passingChecks, slice: nameTagSlice))],
            head: id,
            transcript: [
                TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000b1")!, date: date,
                               .user(text: "A name tag for Ada, with an orange rim.", selection: nil, attachments: [])),
                TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000b2")!, date: date, .iteration(id)),
            ],
            mesh: MeshFixtures.box(size: size, bodies: nameTagBodies.map { .init(label: $0.label, colour: $0.colour) }),
            bodies: nameTagBodies,
            size: size,
            checks: passingChecks,
            sliceSummary: nameTagSlice,
            sliceIsCurrent: true,
            printer: printer,
            activity: Activity(.idle, "Sliced", figures: nameTagSlice))
    }

    public nonisolated static let nameTagBodies = [
        DesignBody(label: "tag", colour: "#F7F3E8", designColour: "#F7F3E8", slot: 1),
        DesignBody(label: "name", colour: "#1A1A1A", designColour: "#1A1A1A", slot: 2),
        DesignBody(label: "rim", colour: "#FFA500", designColour: "#FFA500", slot: 3),
    ]

    public nonisolated static let nameTagSlice = SliceSummary(
        seconds: 1512, grams: 7.42, metres: 2.45, layers: 15,
        presets: SlicePresets(machine: "Bambu Lab P2S 0.4 nozzle", process: "0.20mm Standard @BBL P2S", plate: "Textured PEI Plate"),
        filaments: [
            FilamentUsage(slot: 1, name: "Bambu PLA Basic", grams: 5.01, metres: 1.65, colour: "#F7F3E8", wastedGrams: 1.8),
            FilamentUsage(slot: 2, name: "Bambu PLA Basic", grams: 0.87, metres: 0.29, colour: "#1A1A1A", wastedGrams: 0.8),
            FilamentUsage(slot: 3, name: "Bambu PLA Basic", grams: 1.54, metres: 0.51, colour: "#FFA500", wastedGrams: 1.3),
        ],
        filamentChanges: 6, wastedGrams: 3.9, bodies: nameTagBodies)

    /// The tray while the agent is part-way through a turn, waiting on a permission request.
    public static func trayTurnRunning() -> DesignState {
        let state = tray()
        state.isTurnRunning = true
        state.sliceIsCurrent = false
        state.transcript += [
            TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-000000000091")!, date: state.transcript.last!.date.addingTimeInterval(30),
                           .user(text: "Add a label recess on the front.", selection: nil, attachments: [])),
            TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-000000000092")!, date: state.transcript.last!.date.addingTimeInterval(40),
                           .activity(ToolActivity(toolID: "t9", tool: "Edit", running: "Editing the design", done: "Edited the design"))),
            TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-000000000093")!, date: state.transcript.last!.date.addingTimeInterval(50),
                           .permission(PermissionCard(id: "p2", tool: "Bash", summary: "python -c 'import build123d'"))),
        ]
        state.activity = Activity(.waitingForUser, "Claude is waiting for you")
        return state
    }

    /// The tray after a parameter was set to a value that does not build.
    public static func trayValueDoesNotBuild() -> DesignState {
        let state = tray()
        state.pendingValues = ["DIVIDERS": .number(40)]
        state.failedValue = FailedValue(parameter: "DIVIDERS", value: .number(40), message: "the dividers leave no room for compartments")
        state.sliceIsCurrent = false
        state.activity = Activity(.failed, "This value does not build")
        return state
    }

    /// A plain mesh brought in from a model file, with its credit.
    public static func importedMesh() -> DesignState {
        let size: [Double] = [48, 48, 30]
        let id = UUID(uuidString: "00000000-0000-4000-8000-0000000000a1")!
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        return DesignState(
            title: "Generated Knob",
            iterations: [Iteration(id: id, kind: .imported, date: date, summary: "Imported generated-knob.3mf", codeHash: "d4",
                                   metrics: IterationMetrics(size: size, volume: 41_000, triangles: 12, checks: passingChecks, slice: slice(minutes: 38, grams: 21.4)))],
            head: id,
            transcript: [
                TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000a1")!, date: date,
                               .note("Imported generated-knob.3mf: 12 triangles, 48 × 48 × 30 mm. It has no CAD faces, so a click selects a point on its surface.")),
                TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000a2")!, date: date, .iteration(id)),
            ],
            mesh: MeshFixtures.plainBox(size: size),
            size: size,
            checks: passingChecks,
            sliceSummary: slice(minutes: 38, grams: 21.4),
            sliceIsCurrent: true,
            source: SourceAttribution(title: "Generated Knob", designer: "Test Designer", profileAuthor: "Test Profile Author",
                                      licence: "Standard Digital File License"),
            sourceTerms: LicenceTerms(sharing: .forbidden, requiresCredit: false, allowsCommercialUse: false),
            printer: printer,
            activity: Activity(.idle, "Sliced", figures: slice(minutes: 38, grams: 21.4)))
    }

    /// What the fixtures' slices were made for.
    public nonisolated static let printer = PrinterSettings(
        model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic")

    public nonisolated static let passingChecks = [
        Check(name: "valid solid", status: .ok, detail: "one closed solid"),
        Check(name: "size", status: .ok, detail: "100 x 60 x 25 mm, as expected"),
        Check(name: "volume", status: .ok, detail: "31400 mm3, within the expected range"),
        Check(name: "fits the printer", status: .ok, detail: "fits the 256 x 256 x 256 mm build volume"),
        Check(name: "overhangs", status: .warn, detail: "2% of the surface overhangs more than 45 degrees"),
    ]

    public nonisolated static let trayParameters = [
        Parameter(name: "LENGTH", value: .number(100), kind: .length, unit: "mm", range: 40...250, group: "Outside", line: 6),
        Parameter(name: "WIDTH", value: .number(60), kind: .length, unit: "mm", range: 30...250, group: "Outside", line: 7),
        Parameter(name: "HEIGHT", value: .number(25), kind: .length, unit: "mm", range: 10...100, group: "Outside", line: 8),
        Parameter(name: "WALL", value: .number(2), kind: .length, unit: "mm", range: 1.2...4, hint: "1.2..4", group: "Walls", line: 11),
        Parameter(name: "DIVIDERS", value: .number(2), kind: .count, unit: "count", range: 0...8, group: "Walls", line: 12),
        Parameter(name: "CORNER_ANGLE", value: .number(0), kind: .angle, unit: "deg", range: 0...30, group: "Walls", line: 13),
        Parameter(name: "ROUNDED", value: .flag(true), kind: .flag, group: "Walls", line: 14),
        Parameter(name: "LABEL", value: .text("M3"), kind: .text, group: "Label", line: 17),
    ]

    public nonisolated static func slice(minutes: Double, grams: Double) -> SliceSummary {
        let metres = (grams / 3.035 * 100).rounded() / 100
        return SliceSummary(
            seconds: minutes * 60, grams: grams, metres: metres, layers: 125,
            presets: SlicePresets(machine: "Bambu Lab P2S 0.4 nozzle", process: "0.20mm Standard @BBL P2S", plate: "Textured PEI Plate"),
            filaments: [FilamentUsage(slot: 1, name: "Bambu PLA Basic @BBL P2S", grams: grams, metres: metres, colour: "#00AE42")])
    }
}
