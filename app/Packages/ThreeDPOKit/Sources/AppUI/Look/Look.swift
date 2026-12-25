import SwiftUI
import Viewport

/// What the app's windows are made of, in one place: colours, type, shapes and spacing here, and
/// the 3D view's light, lines and grid in `viewport`. A view takes these from its environment
/// (`@Environment(\.look)`) and has no numbers of its own for them.
///
/// It is a workbench: a drawing on cream paper with its sizes beside it in ink, on slate in dark.
/// Orange is the app's own and marks only what is: the selected face, the way to the printer and
/// the name. Everything else that can be pressed is the system's, in the user's own accent
/// colour, and so are the toolbar, the sidebar, forms and glass.
struct Look: Sendable {
    static let standard = Look()

    var colours = Colours()
    var type = TypeStyles()
    var shape = Shape()
    var space = Spacing()
    var viewport = ViewportLook.standard

    /// Each is given for light and for dark, and where it matters again for Increase Contrast.
    struct Colours: Sendable {
        /// The app's own orange, for symbols and lines.
        var own = Ink(0xB84A00, dark: 0xFF9A3C)
        /// The same behind white words or a white symbol, which are 4.5 to 1 on it or better.
        var ownFill = Ink(0xB84A00, dark: 0xC2560A)

        // For symbols only, never for words: see `AccessibilityRulesTests`.
        var passed = Ink(0x4F7A3A, dark: 0x9CC27E)
        var caution = Ink(0xC98A00, dark: 0xF2C14E)
        /// The agent is waiting for an answer, or something did not work and was got over.
        var attention = Ink(0xD96A00, dark: 0xFF9A3C)
        var failed = Ink(0xC9302C, dark: 0xFF6B61)

        /// Behind the inspector, Settings and the like: the paper.
        var panel = Ink(0xF7F2E8, dark: 0x1D212A, strong: 0xFFFFFF, strongDark: 0x000000)
        /// Behind what the user said, and its words.
        var message = Ink(0x2B303B, dark: 0x3A414F, strong: 0x000000, strongDark: 0x3A414F)
        var messageText = Ink(0xF7F4EE, dark: 0xF7F4EE, strong: 0xFFFFFF, strongDark: 0xFFFFFF)
        /// Behind the selected face or a file, where it goes with a message.
        var chip = Ink(0xF1DCC5, dark: 0x453526)
        /// A pin and its number: ink on paper and the other way round in dark, as the sizes beside the
        /// part are and as the 3D view draws it.
        var pin = Ink(0x262A33, dark: 0xEDE8DE, strong: 0x000000, strongDark: 0xFFFFFF)
        var pinNumber = Ink(0xFFFDF8, dark: 0x20252E, strong: 0xFFFFFF, strongDark: 0x000000)
        /// Behind a question, an example or an iteration.
        var card = Ink(0xFFFDF8, dark: 0x262B35, strong: 0xFFFFFF, strongDark: 0x000000)
        var cardBorder = Ink(0xCFC4AE, dark: 0x454C5A, strong: 0x000000, strongDark: 0xFFFFFF)
        /// Behind a piece of code.
        var code = Ink(0xEDE5D5, dark: 0x2B313D)
        var prompt = Ink(0xFFFDF8, dark: 0x262B35, strong: 0xFFFFFF, strongDark: 0x000000)
        var promptBorder = Ink(0x8C8371, dark: 0x6B7384, strong: 0x000000, strongDark: 0xFFFFFF)
        /// Behind what is written over the part, which has the 3D view under it.
        var caption = Ink(0xFFFDF8, dark: 0x20252E, strong: 0xFFFFFF, strongDark: 0x000000)
        var captionOpacity = 0.94
        /// Ink, as the lines of the drawing are.
        var captionBorder = Ink(0x2B303B, dark: 0x8A909C, strong: 0x000000, strongDark: 0xFFFFFF)
    }

    struct TypeStyles: Sendable {
        /// The part's size, over the part, as a drawing has it.
        var size = Font.system(size: 17, weight: .semibold).width(.condensed)
        /// A print figure that stands on its own.
        var figure = Font.system(size: 17, weight: .semibold).width(.condensed)
        /// The figures in the toolbar and beside an iteration.
        var status = Font.system(size: 13, weight: .medium).width(.condensed)
        /// What happened in a conversation, beside what was said.
        var event = Font.callout
        /// The heading of a question in the conversation.
        var question = Font.callout.weight(.semibold)
        /// Whatever explains the line above it.
        var detail = Font.caption
        /// What stands where a part would be.
        var empty = Font.title2.weight(.semibold)
    }

    /// Corner radii: paper is cut nearly square, and only what was said is round.
    struct Shape: Sendable {
        var message: CGFloat = 12
        var card: CGFloat = 4
        var example: CGFloat = 4
        var code: CGFloat = 3
        var prompt: CGFloat = 6
        var caption: CGFloat = 3
        /// An iteration's small picture.
        var picture: CGFloat = 2
    }

    struct Spacing: Sendable {
        /// Between the entries of the conversation.
        var transcript: CGFloat = 12
        /// Around the conversation.
        var transcriptMargin = CGSize(width: 14, height: 12)
        /// From the edge of the part's area to what floats over it.
        var floating: CGFloat = 18
        /// Around the part, for the sizes beside it.
        var marks: CGFloat = 40
        /// The same to its right, where the height is written beside its line.
        var markWords: CGFloat = 76
        /// Inside a capsule that floats over the part.
        var capsule = CGSize(width: 14, height: 8)
    }
}

extension EnvironmentValues {
    @Entry var look = Look.standard
}

/// A colour of the look, as `0xRRGGBB`: in light, in dark, and where it matters in each of them
/// with Increase Contrast. A dynamic `NSColor` does the first two in a SwiftUI view and not the
/// others, so this asks the view's environment itself.
struct Ink: ShapeStyle, Hashable {
    private let light, dark, strong, strongDark: UInt32

    /// - Parameter strong: With Increase Contrast, in light; the same as without it unless given.
    init(_ light: UInt32, dark: UInt32, strong: UInt32? = nil, strongDark: UInt32? = nil) {
        (self.light, self.dark) = (light, dark)
        (self.strong, self.strongDark) = (strong ?? light, strongDark ?? dark)
    }

    func resolve(in environment: EnvironmentValues) -> Color {
        colour(environment.colorScheme, environment.colorSchemeContrast)
    }

    func colour(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast = .standard) -> Color {
        Color(nsColor: Self.colour(scheme == .dark ? contrast == .increased ? strongDark : dark : contrast == .increased ? strong : light))
    }

    /// For what is not SwiftUI, where the window's appearance says it all.
    var nsColor: NSColor {
        NSColor(name: nil) { [self] appearance in
            switch appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) {
            case .darkAqua?: Self.colour(dark)
            case .accessibilityHighContrastAqua?: Self.colour(strong)
            case .accessibilityHighContrastDarkAqua?: Self.colour(strongDark)
            default: Self.colour(light)
            }
        }
    }

    private static func colour(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
