import Core
import Foundation

/// Pins on the 40 x 20 x 10 mm block that the scripted sessions `block-claude-pins` and
/// `block-codex-pins` make in their first turn, with either the fake engine or the real one: the
/// block is centred in x and y and stands on the bed. Their second turn answers `three`.
public enum PinFixtures {
    /// A spot on the top, one on the front and one on the right, by the fake engine's face numbers.
    public static let picks = [
        FacePick(face: 5, point: [-8, -1.5, 10], normal: [0, 0, 1]),
        FacePick(face: 2, point: [15, -10, 2], normal: [0, -1, 0]),
        FacePick(face: 1, point: [20, -6, 7], normal: [1, 0, 0]),
    ]
    public static let notes = ["add a 0.2 in hole here", "thicker here", "make this one like the other side"]

    public static var three: PinList { list(zip(picks, notes).map { ($0, $1) }) }

    /// The request the scripted sessions answer.
    public static var prompt: Prompt { Prompt("Three small changes, please.", pins: three) }

    public static func list(_ pins: [(pick: FacePick, note: String)]) -> PinList {
        pins.reduce(into: PinList()) { $0.add($1.pick, note: $1.note) }
    }
}
