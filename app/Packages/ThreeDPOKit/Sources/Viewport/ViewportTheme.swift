import Metal
import SwiftUI

public enum ViewportAppearance: String, CaseIterable, Sendable {
    case light, dark

    public init(_ scheme: ColorScheme) { self = scheme == .dark ? .dark : .light }
}

/// A look in one appearance.
struct ViewportTheme: Equatable {
    var palette: ViewportLook.Palette
    var style: ViewportLook

    init(_ appearance: ViewportAppearance, style: ViewportLook = .standard, isHighContrast: Bool = false) {
        palette = style.palette(appearance, isHighContrast: isHighContrast)
        self.style = style
    }

    /// The clear colour of an sRGB target is given in linear light.
    var clearColor: MTLClearColor {
        func linear(_ c: Float) -> Double { Double(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)) }
        let background = palette.background
        return MTLClearColor(red: linear(background.x), green: linear(background.y), blue: linear(background.z), alpha: 1)
    }
}
