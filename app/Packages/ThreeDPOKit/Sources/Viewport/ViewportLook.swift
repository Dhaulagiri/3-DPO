import simd

/// What a 3D view looks like, apart from the part in it: colours in light and dark, the light on
/// the part, and how its lines are drawn. It is a drawing on a workbench: a cream part outlined in
/// ink on ruled paper, and on slate in dark.
public struct ViewportLook: Equatable, Sendable {
    public static let standard = ViewportLook()

    var light = Palette(
        background: SIMD4(0.918, 0.890, 0.830, 1), glow: SIMD4(0.972, 0.955, 0.918, 1),
        part: SIMD4(0.995, 0.965, 0.90, 1), highlight: SIMD4(1.0, 0.56, 0.16, 1),
        edge: SIMD4(0.15, 0.165, 0.20, 1), hiddenEdge: SIMD4(0.15, 0.165, 0.20, 0),
        grid: SIMD4(0.42, 0.36, 0.26, 0.42), marks: SIMD4(0.15, 0.165, 0.20, 1))
    var dark = Palette(
        background: SIMD4(0.098, 0.110, 0.137, 1), glow: SIMD4(0.165, 0.182, 0.220, 1),
        part: SIMD4(0.56, 0.565, 0.57, 1), highlight: SIMD4(1.0, 0.54, 0.13, 1),
        edge: SIMD4(0.055, 0.062, 0.08, 1), hiddenEdge: SIMD4(0, 0, 0, 0),
        grid: SIMD4(0.93, 0.88, 0.78, 0.075), marks: SIMD4(0.93, 0.91, 0.87, 1))
    // For Increase Contrast: one ground, black or white lines, hidden ones too, and a grid that is
    // plain to see.
    var lightHighContrast = Palette(
        background: SIMD4(1, 1, 1, 1), glow: SIMD4(1, 1, 1, 1),
        part: SIMD4(1, 0.98, 0.94, 1), highlight: SIMD4(1.0, 0.56, 0.16, 1),
        edge: SIMD4(0, 0, 0, 1), hiddenEdge: SIMD4(0, 0, 0, 0.5),
        grid: SIMD4(0, 0, 0, 0.5), marks: SIMD4(0, 0, 0, 1))
    var darkHighContrast = Palette(
        background: SIMD4(0, 0, 0, 1), glow: SIMD4(0, 0, 0, 1),
        part: SIMD4(0.75, 0.76, 0.77, 1), highlight: SIMD4(1.0, 0.54, 0.13, 1),
        edge: SIMD4(0, 0, 0, 1), hiddenEdge: SIMD4(1, 1, 1, 0.4),
        grid: SIMD4(1, 1, 1, 0.2), marks: SIMD4(1, 1, 1, 1))
    var lighting = Lighting()
    /// The width of the part's edges and of the grid's lines, in points.
    var lineWidth: Float = 1.25
    var gridWidth: Float = 0.75
    /// The width of the line round the whole of what is seen of the part, in points.
    var outline: Float = 1.6
    /// The least a body's brightest channel is drawn with. On a body as dark as the ink, its edges
    /// would be lost.
    var darkestBody: Float = 0.27
    var selection = SelectionMark()

    /// How the selected face of a part in several colours is told from the rest, whatever the colour
    /// of its body, orange included: hatched, as a drawing marks a cut, and with a line round it that
    /// is ink on white. All in points.
    struct SelectionMark: Equatable, Sendable {
        /// From one line of the hatching to the next, and how wide each is.
        var pitch: Float = 10
        var hatch: Float = 2
        var line: Float = 2
        var ground: Float = 5
    }

    /// Colours as sRGB components with alpha. The GPU blends in linear light, where a little white
    /// over dark shows far more than the same amount of black over light; hence the uneven alphas.
    struct Palette: Equatable, Sendable {
        /// The ground, and what it is behind the middle of the view.
        var background, glow: SIMD4<Float>
        /// The part, and its selected face.
        var part, highlight: SIMD4<Float>
        var edge, hiddenEdge, grid: SIMD4<Float>
        /// The sizes beside the part: ink, never the orange of what is selected.
        var marks: SIMD4<Float>
    }

    /// A light at the eye, a lamp that stands still in the room, and light from everywhere, as
    /// shares of the part's own colour.
    struct Lighting: Equatable, Sendable {
        var head: Float = 0.13
        var lamp: Float = 0.34
        var ambient: Float = 0.72
        /// How much light the part takes from itself: its shadow on itself, and its corners.
        var shadow: Float = 0.42
    }

    /// What a body in the filament colour `#RRGGBB` is drawn in. `nil` for one without a colour, which
    /// is drawn as a part in one filament is.
    func body(_ colour: String?) -> SIMD4<Float>? {
        guard let colour, colour.count == 7, colour.hasPrefix("#"), let hex = UInt32(colour.dropFirst(), radix: 16) else { return nil }
        let own = SIMD3(Float(hex >> 16), Float(hex >> 8 & 0xFF), Float(hex & 0xFF)) / 255
        return SIMD4(own + max(0, darkestBody - own.max()), 1)
    }

    func palette(_ appearance: ViewportAppearance, isHighContrast: Bool) -> Palette {
        switch (appearance, isHighContrast) {
        case (.light, false): light
        case (.dark, false): dark
        case (.light, true): lightHighContrast
        case (.dark, true): darkHighContrast
        }
    }
}
