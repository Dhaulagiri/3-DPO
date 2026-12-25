import AppKit
import Testing
import simd
@testable import Viewport

/// The sizes beside the part: ink that can be read on the ground, and over a part of any colour.
@Suite struct SizeMarks {
    /// The contrast of two colours as WCAG counts it, from 1 to 21.
    private func ratio(_ one: SIMD4<Float>, _ other: SIMD4<Float>) -> Float {
        func light(_ c: SIMD4<Float>) -> Float {
            let linear = [c.x, c.y, c.z].map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2] + 0.05
        }
        return max(light(one), light(other)) / min(light(one), light(other))
    }

    /// AA asks for 4.5 to 1 of words this small, and AAA for 7.
    @Test(arguments: ViewportAppearance.allCases, [false, true])
    func canBeReadOnTheGround(_ appearance: ViewportAppearance, isHighContrast: Bool) {
        let palette = ViewportTheme(appearance, isHighContrast: isHighContrast).palette
        for ground in [palette.background, palette.glow] {
            #expect(ratio(palette.marks, ground) >= (isHighContrast ? 20 : 7), "\(ratio(palette.marks, ground))")
        }
        #expect(ratio(palette.marks, palette.highlight) > 1.5, "not taken for what is selected")
    }

    /// Filament comes in every colour, that of the ink among them.
    @Test(arguments: ViewportAppearance.allCases, [SIMD4<Float>(1, 1, 1, 1), SIMD4(0, 0, 0, 1), SIMD4(0.5, 0.5, 0.5, 1), SIMD4(0.8, 0.1, 0.1, 1), SIMD4(0.15, 0.165, 0.20, 1)])
    @MainActor func haveARimOverAPartOfAnyColour(_ appearance: ViewportAppearance, part: SIMD4<Float>) throws {
        let palette = ViewportTheme(appearance).palette
        func colour(_ c: SIMD4<Float>) -> NSColor { NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1) }
        let marks = MarksLayer()
        marks.frame = CGRect(x: 0, y: 0, width: 200, height: 60)
        marks.draw([.init(from: CGPoint(x: 10, y: 30.5), to: CGPoint(x: 190, y: 30.5)), nil, nil], labels: ["3.94 in"],
                   ink: colour(palette.marks), ground: colour(palette.glow), scale: 1)
        let context = try #require(CGContext(data: nil, width: 200, height: 60, bitsPerComponent: 8, bytesPerRow: 800,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(colour(part).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 60))
        marks.render(in: context)
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        func isNear(_ c: SIMD4<Float>, x: Int, y: Int) -> Bool {
            (0..<3).allSatisfy { abs(Float(bytes[y * 800 + x * 4 + $0]) / 255 - c[$0]) < 0.06 }
        }
        // Down through the line, which fills one row of pixels: rim, ink and rim.
        #expect(isNear(palette.marks, x: 40, y: 29), "the line is ink")
        #expect(isNear(palette.glow, x: 40, y: 27) && isNear(palette.glow, x: 40, y: 31), "and has a rim")
        #expect(isNear(part, x: 40, y: 20))
        // The words the same: both colours are there, whatever is behind them.
        let words = (70..<130).flatMap { x in (20..<40).map { (x, $0) } }
        #expect(words.filter { isNear(palette.marks, x: $0.0, y: $0.1) }.count > 40)
        #expect(words.filter { isNear(palette.glow, x: $0.0, y: $0.1) }.count > 40)
    }
}
