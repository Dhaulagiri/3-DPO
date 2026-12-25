import AppKit
@testable import AppUI
import Core
import Foundation
import TestSupport

/// Designs with pins on them, for the pictures and the tests of the window.
@MainActor enum PinScenes {
    static let first = UUID(uuidString: "00000000-0000-4000-8000-0000000000d1")!, second = UUID(uuidString: "00000000-0000-4000-8000-0000000000d2")!

    static let faces = ["-X", "+X", "-Y", "+Y", "-Z", "+Z"].map { NamedFace(label: "Flat face facing \($0)", place: "") }

    private static func item(_ number: Int, _ kind: TranscriptItem.Kind, pinned: PinnedRequest? = nil) -> TranscriptItem {
        TranscriptItem(id: UUID(uuidString: "00000000-0000-4000-9000-0000000000d\(number)")!, date: Date(timeIntervalSince1970: 1_798_000_000), kind, pinned: pinned)
    }

    private static func iteration(_ id: UUID, parent: UUID? = nil, size: [Double], _ summary: String) -> Iteration {
        Iteration(id: id, parent: parent, kind: .agent, date: Date(timeIntervalSince1970: 1_798_000_000), summary: summary, codeHash: id.uuidString,
                  metrics: IterationMetrics(size: size, volume: size.reduce(1, *), triangles: 12, checks: [], slice: DesignFixtures.slice(minutes: 58, grams: 4)))
    }

    /// The 40 x 20 x 10 mm block that `PinFixtures` are on.
    static func block() -> DesignState {
        let size: [Double] = [40, 20, 10]
        return DesignState(
            title: "Block", iterations: [iteration(first, size: size, "Make a block")], head: first,
            transcript: [
                item(1, .user(text: "Make a block 40 x 20 x 10 mm.", selection: nil, attachments: [])),
                item(2, .assistant(text: "The block is built and passes every check.")), item(3, .iteration(first)),
            ],
            mesh: MeshFixtures.box(size: size), faces: faces, size: size, sliceSummary: DesignFixtures.slice(minutes: 58, grams: 4), sliceIsCurrent: true,
            printer: DesignFixtures.printer, activity: Activity(.idle, "Sliced", figures: DesignFixtures.slice(minutes: 58, grams: 4)))
    }

    static let sent = SentPins.of(PinFixtures.three)

    enum SentPins {
        /// As the session keeps them once the engine has found each spot.
        static func of(_ pins: PinList) -> [SentPin] {
            let labels = ["-X", "+X", "-Y", "+Y", "-Z", "+Z"]
            return pins.map {
                SentPin(number: $0.number, note: $0.line, point: $0.point, normal: $0.normal, label: "Flat face facing \(labels[$0.face])",
                        signature: FaceSignature(type: "plane", vector: [Double($0.face)]))
            }
        }
    }

    /// The block after the request with three pins has made it into another part.
    static func blockAfterPins() -> DesignState {
        let state = block()
        state.transcript += [
            item(4, .user(text: "Three small changes, please.", selection: nil, attachments: []), pinned: PinnedRequest(iteration: first, pins: sent)),
            item(5, .assistant(text: "**Pin 1:** a 0.2 in hole. **Pin 2:** thicker. **Pin 3:** not changed.")), item(6, .iteration(second)),
        ]
        state.iterations.append(iteration(second, parent: first, size: [40, 24, 10], "Three small changes, please."))
        (state.head, state.size, state.mesh) = (second, [40, 24, 10], MeshFixtures.box(size: [40, 24, 10]))
        return state
    }

    static func blockSteppedBack() -> DesignState {
        let state = blockAfterPins()
        (state.previewing, state.size, state.mesh) = (first, [40, 20, 10], MeshFixtures.box(size: [40, 20, 10]))
        return state
    }

    static var twelve: PinList {
        PinFixtures.list((0..<PinList.most).map { index in
            (FacePick(face: 5, point: [-17 + Double(index % 6) * 6.6, index < 6 ? -5 : 5, 10], normal: [0, 0, 1]), "hole number \(index + 1), 0.1 in across")
        })
    }

    /// Two spots on the imported 48 x 48 x 30 mm model.
    static var onTheKnob: PinList {
        PinFixtures.list([
            (FacePick(face: 0, point: [6, -4, 30], normal: [0, 0, 1]), "a 0.3 in hole here, 0.5 in deep"),
            (FacePick(face: 0, point: [10, -24, 12], normal: [0, -1, 0]), "a flat spot for a label"),
        ])
    }

    static func place(_ pins: PinList, in model: WindowModel) {
        for pin in pins {
            model.placePin(at: pin.pick)
            if let number = model.pins.selected { model.setNote(pin.note, of: number) }
        }
        model.finishNote()
        model.promptWantsFocus = false
    }

    /// The note takes the keyboard on a later turn, and its caret would blink in the picture.
    static func settle(_ window: TestWindow) async {
        await window.settle()
        window.window.makeFirstResponder(nil)
        await window.settle()
    }
}
