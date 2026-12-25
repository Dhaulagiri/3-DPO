import Core

/// A prompt offered in an empty conversation. It goes to the agent as it is, so each system of units
/// has round sizes of its own instead of converted ones.
public struct StarterExample: Sendable {
    /// For a run that tries one of them (`scripts/acceptance.sh --example <name>`).
    public let name: String
    let imperial: String
    let metric: String
    /// Whether it asks for more than one colour.
    public var isColoured = false

    public static let all = [
        StarterExample(name: "tray", imperial: "A small-parts tray, 4 × 2.5 × 1 in, with three compartments.", metric: "A small-parts tray, 100 × 60 × 25 mm, with three compartments."),
        StarterExample(name: "hook", imperial: "A headphone hook that clips onto a 1 in desk edge.", metric: "A headphone hook that clips onto a 25 mm desk edge."),
        StarterExample(name: "knob", imperial: "A knob for a 0.25 in D-shaft, 1.25 in across.", metric: "A knob for a 6 mm D-shaft, 30 mm across."),
        StarterExample(name: "dinosaur", imperial: "A chubby little dinosaur, 2.7 in long, with three blunt horns, in one color.", metric: "A chubby little dinosaur, 70 mm long, with three blunt horns, in one color."),
        StarterExample(name: "bee", imperial: "A chubby bumblebee, 2.4 in tall, with yellow and black stripes and a cream collar and wings.", metric: "A chubby bumblebee, 60 mm tall, with yellow and black stripes and a cream collar and wings.", isColoured: true),
    ]

    public func prompt(in units: DisplayUnits) -> String { units == .imperial ? imperial : metric }
}
