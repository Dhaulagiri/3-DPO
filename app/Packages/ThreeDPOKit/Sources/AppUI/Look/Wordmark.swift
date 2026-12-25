import SwiftUI

/// The app's name as it is drawn in `docs/design/wordmark.svg`: letters of one line width, as a
/// nozzle lays them, and a bead of orange for the hyphen. It needs no font.
struct Wordmark: View {
    @Environment(\.colorScheme) private var scheme
    let height: CGFloat

    /// The drawing's own size, without the empty margin round it.
    private static let size = CGSize(width: 1862, height: 488)
    private static let bead = [0xFFC070, 0xFF8F26, 0xD95F08].map { Ink($0, dark: $0).colour(.light) }

    var body: some View {
        Canvas { context, size in
            let scale = size.height / Self.size.height
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: 0, y: -36)
            context.stroke(Self.letters, with: .color(Ink(0x262B35, dark: 0xF7F4EE).colour(scheme)), style: StrokeStyle(lineWidth: 84, miterLimit: 8))
            context.fill(Self.hyphen, with: .linearGradient(Gradient(stops: [.init(color: Self.bead[0], location: 0), .init(color: Self.bead[1], location: 0.45), .init(color: Self.bead[2], location: 1)]),
                                                            startPoint: CGPoint(x: 0, y: 232), endPoint: CGPoint(x: 0, y: 326)))
        }
        .frame(width: height * Self.size.width / Self.size.height, height: height)
        .accessibilityElement().accessibilityLabel("3-DPO").accessibilityAddTraits(.isImage)
    }

    private static let letters = Path { path in
        path.addLines([CGPoint(x: 62, y: 92), CGPoint(x: 292, y: 92), CGPoint(x: 180, y: 242)])
        path.addArc(center: CGPoint(x: 183.7, y: 359.9), radius: 118, startAngle: .degrees(-91.8), endAngle: .degrees(161.2), clockwise: false)
        path.move(to: CGPoint(x: 662, y: 92))
        path.addLines([CGPoint(x: 662, y: 92), CGPoint(x: 662, y: 468), CGPoint(x: 746, y: 468)])
        path.addArc(center: CGPoint(x: 746, y: 280), radius: 188, startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
        path.closeSubpath()
        path.addLines([CGPoint(x: 1096, y: 510), CGPoint(x: 1096, y: 92), CGPoint(x: 1206, y: 92)])
        path.addArc(center: CGPoint(x: 1206, y: 206), radius: 114, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
        path.addLine(to: CGPoint(x: 1096, y: 320))
        path.addEllipse(in: CGRect(x: 1444, y: 92, width: 376, height: 376))
    }

    private static let hyphen = Path { path in
        path.move(to: CGPoint(x: 428, y: 236))
        path.addCurve(to: CGPoint(x: 516, y: 234), control1: CGPoint(x: 460, y: 226), control2: CGPoint(x: 486, y: 238))
        path.addCurve(to: CGPoint(x: 576, y: 278), control1: CGPoint(x: 544, y: 230), control2: CGPoint(x: 576, y: 230))
        path.addCurve(to: CGPoint(x: 518, y: 322), control1: CGPoint(x: 576, y: 326), control2: CGPoint(x: 546, y: 326))
        path.addCurve(to: CGPoint(x: 428, y: 322), control1: CGPoint(x: 488, y: 318), control2: CGPoint(x: 460, y: 332))
        path.addCurve(to: CGPoint(x: 390, y: 279), control1: CGPoint(x: 402, y: 314), control2: CGPoint(x: 390, y: 300))
        path.addCurve(to: CGPoint(x: 428, y: 236), control1: CGPoint(x: 390, y: 258), control2: CGPoint(x: 404, y: 243))
        path.closeSubpath()
    }
}
