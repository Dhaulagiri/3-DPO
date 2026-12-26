import Foundation
import SwiftUI

/// A colour in plain words, for whoever does not see it or cannot tell it from its neighbour: every
/// swatch in the app stands beside one of these.
struct ColorName: Hashable {
    let name: String
    let hex: String

    /// The colours filament is usually sold in, which a piece's menu offers.
    static let usual = [
        ColorName(name: "White", hex: "#FFFFFF"), ColorName(name: "Cream", hex: "#F4E3BC"), ColorName(name: "Yellow", hex: "#F7D21E"),
        ColorName(name: "Orange", hex: "#FF8C1A"), ColorName(name: "Red", hex: "#C9252D"), ColorName(name: "Pink", hex: "#F29BB8"),
        ColorName(name: "Purple", hex: "#7A3FB0"), ColorName(name: "Blue", hex: "#2358C9"), ColorName(name: "Light blue", hex: "#8CC8F0"),
        ColorName(name: "Green", hex: "#3E9B3E"), ColorName(name: "Brown", hex: "#7B4A23"), ColorName(name: "Gray", hex: "#808080"),
        ColorName(name: "Black", hex: "#161616"),
    ]

    private static let more = [
        ColorName(name: "Light gray", hex: "#C4C4C4"), ColorName(name: "Dark gray", hex: "#454545"), ColorName(name: "Tan", hex: "#CDA878"),
        ColorName(name: "Light yellow", hex: "#FBF09A"), ColorName(name: "Gold", hex: "#C9992B"), ColorName(name: "Dark red", hex: "#6E1319"),
        ColorName(name: "Magenta", hex: "#D31C82"), ColorName(name: "Light purple", hex: "#C3A8E6"), ColorName(name: "Dark purple", hex: "#3B1A5C"),
        ColorName(name: "Dark blue", hex: "#152A5E"), ColorName(name: "Teal", hex: "#178A8A"), ColorName(name: "Light green", hex: "#A9DBA0"),
        ColorName(name: "Green", hex: "#6FA36B"), ColorName(name: "Dark green", hex: "#1C5530"), ColorName(name: "Olive", hex: "#77762B"),
    ]

    /// The nearest plain name for `#RRGGBB`: "Green" for "#00AE42". The distance is the one the eye
    /// sees, so that a dark green is not taken for a gray.
    static func of(_ hex: String?) -> String {
        guard let hex, let wanted = lab(hex) else { return "No color" }
        func distance(_ other: ColorName) -> Double {
            let other = lab(other.hex)!
            return zip(wanted, other).map { ($0 - $1) * ($0 - $1) }.reduce(0, +)
        }
        return (usual + more).min { distance($0) < distance($1) }!.name
    }

    /// Red, green and blue from 0 to 1. `nil` if it is not written `#RRGGBB`.
    static func parts(_ hex: String) -> [Double]? {
        guard hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return [16, 8, 0].map { Double(value >> $0 & 0xFF) / 255 }
    }

    /// OKLab, where equal distances look equally far apart.
    private static func lab(_ hex: String) -> [Double]? {
        guard let parts = parts(hex) else { return nil }
        let c = parts.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        let l = cbrt(0.4122214708 * c[0] + 0.5363325363 * c[1] + 0.0514459929 * c[2])
        let m = cbrt(0.2119034982 * c[0] + 0.6806995451 * c[1] + 0.1073969566 * c[2])
        let s = cbrt(0.0883024619 * c[0] + 0.2817188376 * c[1] + 0.6299787005 * c[2])
        return [
            0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
        ]
    }
}

extension Color {
    /// `#RRGGBB`, as designs and the slicer write a filament's colour.
    init?(hex: String?) {
        guard let hex, let parts = ColorName.parts(hex) else { return nil }
        self.init(.sRGB, red: parts[0], green: parts[1], blue: parts[2])
    }

    /// The same as `#RRGGBB`, without its opacity.
    var hex: String? {
        guard let rgb = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return "#" + [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
            .map { String(format: "%02X", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }
}

/// A filament's colour, with a line round it so that white shows on paper and black on slate. It says
/// nothing by itself: its name is always beside it.
struct Swatch: View {
    @Environment(\.look) private var look
    let hex: String?
    var size: CGFloat = 14

    var body: some View {
        Circle().fill(Color(hex: hex) ?? .clear)
            .overlay { Circle().strokeBorder(look.colours.captionBorder) }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// The same as a picture, which is all that a menu's items can show.
    static func picture(_ hex: String) -> Image {
        let picture = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { area in
            let circle = NSBezierPath(ovalIn: area.insetBy(dx: 1, dy: 1))
            (Color(hex: hex).map(NSColor.init) ?? .clear).setFill()
            circle.fill()
            NSColor(white: 0.5, alpha: 1).setStroke()
            circle.stroke()
            return true
        }
        return Image(nsImage: picture)
    }
}
