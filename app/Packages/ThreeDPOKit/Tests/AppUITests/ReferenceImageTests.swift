import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport
import Testing

/// Every view, in the real window at 1280 × 800, compared with a committed picture in
/// `ReferenceImages/`. To make the pictures again after a deliberate change:
///
///     THREEDPO_RECORD_IMAGES=1 swift test --package-path app/Packages/ThreeDPOKit --filter ReferenceImageTests
///
/// and look at them before committing. When a comparison fails, the picture it got is written to
/// the temporary folder the failure names. A window that is late on a busy Mac is given time to
/// get there; one that is wrong stays wrong.
@MainActor @Suite(.serialized) struct ReferenceImageTests {
    /// A pixel counts as different when a channel is off by more than this, out of 255. Between
    /// runs on one Mac no pixel gets there: up to 8 pixels change, by a shade or two.
    static let threshold = 24
    /// How many different pixels are let through, out of 1,024,000. Less than a letter of text.
    static let allowance = 10

    static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(component: "ReferenceImages")

    enum Scene: String, CaseIterable {
        case empty, conversation, design, designEnd, iterations, earlierIteration, selection, promptFilled
        case turnRunning, planWaiting, doesNotBuild, importedModel, pointSelected, failures
        case metricEmpty, metricDesign, metricSelection, toolkitWords, toolkitFace, toolkitChecks, agentMessage
        case modelSource, modelChanges, printerCommands
        case supports, supportsMetric, supportsCheck, supportsConversation
        case facesListed
        case copies, copiesTooMany
        case printWith, printWithProblems
        case tooBig, split, splitPrint, splitProblem
        case quality, qualityMissing
        case modelChosen, modelRejected
        case colors, colorsEstimate, colorsCostly, colorsFace, colorsPrinter
        case pinPlacing, pinNotes, pinsFull, pinsEarlier, pinImported

        /// A model with everything a file can say about itself, and a page the user has pasted.
        @MainActor static func modelWithSource() -> DesignState {
            let state = DesignFixtures.importedMesh()
            // Shorter above, so that the source is in the picture.
            state.checks = []
            state.source = SourceAttribution(
                title: "Generated Knob", designer: "Test Designer", profileAuthor: "Test Profile Author", licence: "BY-NC-ND",
                pageLink: "https://example.com/models/generated-knob", descriptionText: "A knob.\nFits an 8 mm shaft.")
            state.sourceTerms = LicenceTerms(sharing: .forbidden, requiresCredit: true, allowsCommercialUse: false)
            return state
        }

        /// An imported model with a point on its top selected, in the toolkit's words.
        @MainActor static func importedMeshWithPoint() -> DesignState {
            let state = DesignFixtures.importedMesh()
            state.selection = Selection(
                reference: FaceReference(label: "Point at (12.00, -8.00, 30.00) mm", description: """
                    Selected point on the imported mesh (it has no CAD faces, so the selection is a surface point).
                    - point (12.00, -8.00, 30.00) mm, outward surface normal (0.00, 0.00, 1.00)
                    - height above the bed: 30.00 mm of 30.00 mm
                    Whole mesh: x -24.00..24.00 mm, y -24.00..24.00 mm, z 0.00..30.00 mm. Z is up; the part prints on its z-min face.
                    """, signature: FaceSignature(type: "point", vector: [12, -8, 30])),
                face: nil)
            return state
        }

        /// The tray with everything the toolkit says in millimetres, in its own words: a face, the
        /// checks, a value that does not build, and a message sent about the face.
        @MainActor static func trayInTheToolkitsWords() -> DesignState {
            let state = DesignFixtures.tray()
            let label = "Cylindrical face, ⌀4.20 mm hole"
            state.selection = Selection(
                reference: FaceReference(label: label, description: """
                    Selected face #6 of 22 (index in part.faces()).
                    - type: cylindrical face, concave, curving into the material (a hole, slot end or inside fillet)
                    - radius 2.1 mm (diameter 4.2 mm), sweeps 360 degrees
                    - axis: through (-9.0, 0.0, 0.29) mm along -Z
                    - center of area (-6.9, 0.0, 0.29) mm; area 7.7 mm2
                    - bounding box x -11.1..-6.9 mm, y -2.1..2.1 mm, z 0.0..0.58 mm
                    - borders: #5 plane facing -Z at z=0.0 mm; #7 cone
                    Whole part: x -50.0..50.0 mm, y -30.0..30.0 mm, z 0.0..25.0 mm (100.0 x 60.0 x 25.0 mm). Z is up; the part prints on its z-min face.
                    """, signature: FaceSignature(type: "cylinder", vector: [-6.9, 0, 0.29, 2.77, 0, 0, 0, 2.1])),
                face: 5)
            state.checks = [
                Check(name: "valid solid", status: .ok, detail: "geometry kernel reports a valid shape"),
                Check(name: "size", status: .fail, detail: "100.00 x 60.00 x 25.00 mm, expected 100.00 x 60.00 x 30.00 mm (off in Z)"),
                Check(name: "volume", status: .ok, detail: "31400 mm3 is within the estimated 28000-34000 mm3"),
                Check(name: "fits printer", status: .ok, detail: "fits the 256 x 256 x 256 mm build volume"),
                Check(name: "overhangs", status: .warn, detail: "1575 mm2 overhangs more than 45 degrees; turn the part another way up, chamfer the underside, or turn on supports"),
                Check(name: "bed contact", status: .ok, detail: "6000 mm2 rests on the bed"),
            ]
            state.failedValue = FailedValue(parameter: "WALL", value: .number(4), message: "a wall of 4 mm closes the 3.5 mm slot")
            state.pendingValues = ["WALL": .number(4)]
            state.activity = Activity(.failed, "A check failed")
            state.transcript = [
                TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000b1")!,
                               .note("Imported tray.3mf: 12 triangles, 100 × 60 × 25 mm.")),
                TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000b2")!,
                               .user(text: "Make this 5 mm wide.", selection: label, attachments: [])),
                TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000b3")!,
                               .error("A clearance of 5 mm leaves nothing of a 4.20 mm opening.")),
            ]
            return state
        }

        /// A message with everything an agent writes in Markdown, half of a second one, and a
        /// command that was refused.
        @MainActor static func messageInMarkdown() -> DesignState {
            let state = DesignFixtures.tray()
            let kinds: [TranscriptItem.Kind] = [
                .user(text: "Make a hole in the middle.", selection: nil, attachments: []),
                .activity(ToolActivity(toolID: "t1", tool: "Bash", running: "Running a command: open tray.3mf", done: "", state: .failed,
                                       reason: "3-DPO refused this command and did not run it: an agent may not open links, files or apps on this Mac.")),
                .assistant(text: """
                    ## What changed
                    I cut the hole and the build passed every check.

                    - **Hole size:** 0.24 in, a little over, because printed holes come out small. Set `HOLE_COMPENSATION` to 0 for the exact size.
                    - **Printing:**
                      1. flat on the bed
                      2. without supports

                    ```python
                    HOLE_DIAMETER = 6
                    ```
                    More in [the guide](https://example.com).
                    """),
                .activity(ToolActivity(toolID: "t2", tool: "Read", running: "Reading part.py", done: "Read part.py", state: .ok)),
                .assistant(text: "One thing to check:\n\n- **The wall und"),
            ]
            state.transcript = kinds.enumerated().map { TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000c\($0)")!, $1) }
            state.isTurnRunning = true
            state.activity = Activity(.agentWorking, "Claude is writing…")
            return state
        }

        /// The tray's selected face with the controls that change it.
        @MainActor private static func selectionWithParameters() -> DesignState {
            let state = DesignFixtures.trayWithSelection()
            state.selectionParameters = ["HEIGHT", "WALL"]
            return state
        }

        /// The tray sliced with tree supports, which hold up what its overhang check found.
        @MainActor static func trayWithSupports() -> DesignState {
            let state = trayInTheToolkitsWords()
            state.printer?.supports = .tree
            var slice = DesignFixtures.slice(minutes: 71, grams: 44.9)
            slice.supports = .tree
            (state.sliceSummary, state.sliceIsCurrent) = (slice, true)
            state.iterations[2].metrics?.slice = slice
            state.selection = nil
            (state.failedValue, state.pendingValues) = (nil, [:])
            state.checks = [
                Check(name: "valid solid", status: .ok, detail: "geometry kernel reports a valid shape"),
                Check(name: "overhangs", status: .ok, detail: "1575 mm2 overhangs more than 45 degrees; supports are on and will hold it up"),
            ]
            state.transcript = DesignFixtures.tray().transcript
            state.activity = Activity(.idle, "Sliced", figures: slice)
            return state
        }

        @MainActor private static func metric(_ state: DesignState) -> DesignState {
            state.units = .metric
            return state
        }

        @MainActor func window(dark: Bool) async -> TestWindow {
            func window(_ state: DesignState, sidebar: Bool = false, _ segment: InspectorSegment = .conversation) async -> TestWindow {
                await TestWindow(state, layout: WindowLayout(sidebarShown: sidebar, segment: segment), dark: dark)
            }
            switch self {
            case .empty: return await window(StarterTests.empty())
            case .conversation: return await window(DesignFixtures.tray())
            case .design: return await window(DesignFixtures.tray(), .design)
            case .designEnd:
                let window = await window(DesignFixtures.tray(), .design)
                await window.scrollInspectorToEnd()
                return window
            case .iterations:
                let state = DesignFixtures.tray()
                state.iterations[0].kept = true
                // The tray's own checks include a warning; this iteration has none.
                state.iterations[0].metrics?.checks.removeAll { $0.status != .ok }
                state.iterations[1].undone = true
                return await window(state, sidebar: true)
            case .earlierIteration:
                let state = DesignFixtures.tray()
                state.previewing = state.iterations[0].id
                return await window(state, sidebar: true, .design)
            case .selection: return await window(Self.selectionWithParameters(), .design)
            case .promptFilled:
                let window = await window(DesignFixtures.trayWithSelection())
                window.model.draft = "Make @WALL thicker here,\nas in the sketch."
                window.model.attach([URL(filePath: "/sketch.png")])
                window.model.planFirst = true
                await window.settle()
                return window
            case .modelChosen, .modelRejected:
                let state = DesignFixtures.tray()
                // As long a name as there is likely to be.
                if self == .modelChosen { (state.agent, state.agentModel) = (.codex, nil) }
                state.chosenModel = self == .modelChosen ? "gpt-9.1-stand-in-large" : "large"
                if self == .modelRejected {
                    state.rejectedModel = "large"
                    state.transcript.append(TranscriptItem(.user(text: "Make it taller", selection: nil, attachments: [])))
                    state.transcript.append(TranscriptItem(.error(AgentFailure.rejected(model: "large", by: .claude).message)))
                }
                return await window(state)
            case .turnRunning: return await window(DesignFixtures.trayTurnRunning())
            case .planWaiting:
                let state = DesignFixtures.tray()
                state.planIsWaiting = true
                let window = await window(state)
                window.model.planFirst = true
                await window.settle()
                return window
            case .doesNotBuild: return await window(DesignFixtures.trayValueDoesNotBuild(), .design)
            case .importedModel: return await window(DesignFixtures.importedMesh())
            case .pointSelected: return await window(Self.importedMeshWithPoint(), .design)
            case .metricEmpty: return await window(Self.metric(StarterTests.empty()))
            case .metricDesign: return await window(Self.metric(DesignFixtures.tray()), sidebar: true, .design)
            case .metricSelection: return await window(Self.metric(Self.importedMeshWithPoint()), .design)
            case .toolkitWords: return await window(Self.trayInTheToolkitsWords())
            case .agentMessage: return await window(Self.messageInMarkdown())
            case .toolkitFace: return await window(Self.trayInTheToolkitsWords(), .design)
            case .toolkitChecks:
                let window = await window(Self.trayInTheToolkitsWords(), .design)
                await window.scrollInspectorToEnd()
                return window
            case .modelSource:
                return await window(Self.modelWithSource(), .design)
            case .modelChanges:
                let state = Self.modelWithSource()
                state.measurement = MeshMeasurement(
                    size: [48, 48, 30], volume: 41_000, triangles: 12, bodies: 1, flatBottomArea: 2304,
                    openings: [CircularOpening(axis: "z", centre: [0, 0, 15], diameter: 8)])
                let window = await window(state, .design)
                await window.scrollInspectorToEnd()
                return window
            case .printerCommands:
                let state = Self.modelWithSource()
                state.source?.pageLink = nil
                state.projectPrint = ProjectPrint(layerCommands: 2, choice: nil)
                (state.sliceSummary, state.sliceIsCurrent) = (nil, false)
                state.activity = Activity(.waitingForUser, "Choose how to print this project")
                return await window(state, .design)
            case .supports: return await window(Self.trayWithSupports(), sidebar: true, .design)
            case .supportsMetric: return await window(Self.metric(Self.trayWithSupports()), sidebar: true, .design)
            case .supportsConversation: return await window(Self.trayWithSupports())
            case .supportsCheck:
                let window = await window(Self.trayWithSupports(), .design)
                await window.scrollInspectorToEnd()
                return window
            case .copies: return await window(CopiesTests.fourTrays(), .design)
            case .copiesTooMany: return await window(CopiesTests.tooManyTrays(), .design)
            case .printWith: return await window(PrintWithTests.trayWithLids(), .design)
            case .printWithProblems: return await window(PrintWithTests.trayWithProblems(), .design)
            case .tooBig: return await window(SplitViewTests.tooBig(), .design)
            case .split: return await window(SplitViewTests.shelf(), .design)
            case .splitProblem: return await window(SplitViewTests.shelfThatCannotBeCut(), .design)
            case .splitPrint:
                let window = await window(SplitViewTests.shelf(), .design)
                window.model.layout.openSections = ["pieces": false]
                window.model.show(bed: 1)
                await window.settle()
                return window
            case .quality: return await window(QualityTests.strongTray(), .design)
            case .qualityMissing: return await window(QualityTests.trayWithoutDraft(), .design)
            case .facesListed:
                let window = await window(DesignFixtures.trayWithFaces(), .design)
                window.model.layout.openSections = ["faces": true]
                await window.settle()
                await window.scrollInspectorToEnd()
                return window
            case .colors: return await window(DesignFixtures.nameTag(), .design)
            case .colorsEstimate: return await window(DesignFixtures.postNotSliced(), .design)
            case .colorsCostly: return await window(DesignFixtures.post(), .design)
            case .colorsFace: return await window(DesignFixtures.nameTagWithSelection(), .design)
            case .colorsPrinter:
                let window = await window(DesignFixtures.nameTagWithSelection(), .design)
                let setup = SetupFixtures.setup()
                setup.bambu = BambuAccountModel(FakeBambuAccount())
                window.model.setup = setup
                await window.settle()
                return window
            case .pinPlacing:
                let window = await window(PinScenes.block())
                window.model.togglePlacing()
                window.model.placePin(at: PinFixtures.picks[0])
                window.model.setNote(PinFixtures.notes[0], of: 1)
                await PinScenes.settle(window)
                return window
            case .pinNotes:
                let window = await window(PinScenes.block())
                PinScenes.place(PinFixtures.three, in: window.model)
                window.model.select(pin: 2)
                await PinScenes.settle(window)
                return window
            case .pinsFull:
                let window = await window(PinScenes.block())
                PinScenes.place(PinScenes.twelve, in: window.model)
                window.model.draft = "Three small changes, please."
                await PinScenes.settle(window)
                return window
            case .pinsEarlier:
                let window = await window(PinScenes.blockSteppedBack())
                window.model.select(sentPin: 1)
                await PinScenes.settle(window)
                return window
            case .pinImported:
                let window = await window(DesignFixtures.importedMesh())
                PinScenes.place(PinScenes.onTheKnob, in: window.model)
                window.model.select(pin: 1)
                await PinScenes.settle(window)
                return window
            case .failures:
                let state = DesignFixtures.tray()
                state.checks[1] = Check(name: "size", status: .fail, detail: "100 x 60 x 25 mm, expected 100 x 60 x 30 mm")
                state.iterations[2].metrics?.checks = state.checks
                state.iterations[2].metrics?.slice = nil
                state.sliceSummary = nil
                state.sliceIsCurrent = false
                state.activity = Activity(.failed, "A check failed")
                for (index, kind) in [
                    TranscriptItem.Kind.activity(ToolActivity(toolID: "t5", tool: "Edit", running: "Editing the design", done: "Edited the design", state: .failed)),
                    .error("Claude stopped before it finished."),
                ].enumerated() {
                    state.transcript.append(TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-00000000008\(index)")!, kind))
                }
                return await window(state, sidebar: true)
            }
        }
    }

    /// However far a spinner has turned, a picture shows it the same way round, and it is there.
    @Test(arguments: [Scene.colorsEstimate, .agentMessage])
    func aSpinnerIsDrawnTheSameEachTime(scene: Scene) async throws {
        let window = await scene.window(dark: false)
        let still = try window.picture()
        for turned in [10, 130, 290] {
            let spinners = TestWindow.spinners(in: window.window)
            try #require(!spinners.isEmpty)
            for spinner in spinners { spinner.startAnimation(nil) }
            try await Task.sleep(for: .milliseconds(turned))
            await window.settle()
            #expect(try window.picture().pixelsDiffering(from: still, by: Self.threshold) == 0)
        }
        for spinner in TestWindow.spinners(in: window.window) { spinner.isHidden = true }
        await window.settle()
        #expect(try window.picture().pixelsDiffering(from: still, by: Self.threshold) > 0)
    }

    /// The smallest a design's window can be.
    enum SmallScene: String, CaseIterable { case smallEmpty, smallColors, smallColorsFace, smallPins, smallPinsEarlier }

    @Test(arguments: SmallScene.allCases, [false, true])
    func theSmallestWindowMatchesItsReference(scene: SmallScene, dark: Bool) async throws {
        let state = switch scene {
        case .smallEmpty: StarterTests.empty()
        case .smallColors: DesignFixtures.postNotSliced()
        case .smallColorsFace: DesignFixtures.nameTagWithSelection()
        case .smallPins: PinScenes.block()
        case .smallPinsEarlier: PinScenes.blockSteppedBack()
        }
        let layout = WindowLayout(segment: [.smallColors, .smallColorsFace].contains(scene) ? .design : .conversation)
        let window = await TestWindow(state, layout: layout, size: CGSize(width: 880, height: 560), dark: dark)
        if scene == .smallPins {
            PinScenes.place(PinFixtures.three, in: window.model)
            window.model.select(pin: 2)
            await PinScenes.settle(window)
        }
        if scene == .smallPinsEarlier { window.model.select(sentPin: 1) }
        try await expectReference("\(scene.rawValue)-\(dark ? "dark" : "light")", settle: window.settle, picture: window.picture)
    }

    @Test(arguments: Scene.allCases)
    func viewMatchesItsReference(scene: Scene) async throws { try await Self.expectView(scene, dark: false) }

    static func expectView(_ scene: Scene, dark: Bool) async throws {
        let name = "\(scene.rawValue)-\(dark ? "dark" : "light").png"
        let window = await scene.window(dark: dark)
        let reference = Self.folder.appending(component: name)
        let isRecording = ProcessInfo.processInfo.environment["THREEDPO_RECORD_IMAGES"] != nil
        let expected = isRecording ? nil : try Picture(contentsOf: reference)
        var previous: Picture?
        let picture = try await window.picture { picture in
            defer { previous = picture }
            // With nothing to compare it with, a picture is ready when the next one is the same.
            guard let wanted = expected ?? previous else { return false }
            return picture.pixelsDiffering(from: wanted, by: Self.threshold) <= (isRecording ? 0 : Self.allowance)
        }
        #expect(!window.window.isVisible)
        #expect(picture.width == 1280 && picture.height == 800)
        try #require(!picture.isBlank)
        guard let expected else { return try picture.write(to: reference) }
        let differing = picture.pixelsDiffering(from: expected, by: Self.threshold)
        if differing > Self.allowance {
            let actual = FileManager.default.temporaryDirectory.appending(component: "3dpo-\(name)")
            try picture.write(to: actual)
            let area = picture.area(differingFrom: expected, by: Self.threshold)
            Issue.record("\(name): \(differing) pixels differ, within \(area); what was drawn is in \(actual.path(percentEncoded: false))")
        }
    }
}

/// The views again in the dark appearance. The pictures take longer than any other suite, and
/// `scripts/check.sh` gives each suite a process, so the two halves are drawn side by side.
@MainActor @Suite(.serialized) struct ReferenceImageTestsInDark {
    /// Views that are another one in metric units. The words are checked in the light, and the dark
    /// has nothing to add: each view is here in inches.
    nonisolated static let metric: Set<ReferenceImageTests.Scene> = [.metricEmpty, .metricDesign, .metricSelection, .supportsMetric]

    @Test(arguments: ReferenceImageTests.Scene.allCases.filter { !metric.contains($0) })
    func viewMatchesItsReference(scene: ReferenceImageTests.Scene) async throws {
        try await ReferenceImageTests.expectView(scene, dark: true)
    }
}
