import Core
import SwiftUI

/// What stands where the part would be.
struct NoPart: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        if state.activity.phase == .waitingForUser {
            ContentUnavailableView(state.activity.text, systemImage: "hand.raised", description: Text("The request is in the conversation."))
        } else if let reason = model.setup.whyNothingBuilds {
            ContentUnavailableView("Parts Cannot Be Built Yet", systemImage: "wrench.and.screwdriver", description: Text(reason))
        } else if state.isTurnRunning || state.activity.phase == .building {
            ProgressView(state.activity.text)
        } else if let error = state.buildError {
            let problem = BuildProblem(error)
            EmptyDrawing(title: "The Part Did Not Build", text: model.shown(problem.sentence)) {
                Button("Ask for a Fix") { model.startPrompt(with: "The part did not build. Find out why and fix it.") }
                    .help("Puts a request in the prompt, for you to send")
                ProblemDetails(problem: problem, words: model.shown, isCentred: true).frame(maxWidth: 380)
            }
        } else {
            EmptyDrawing(title: "No Part Yet", text: "Describe a part to start, or drop a picture,\nan STL file or a 3MF file here.") {
                if model.offersStarters { StarterOffers(model: model) }
            }
        }
    }
}

/// The sheet before anything is drawn on it, and why.
private struct EmptyDrawing<Actions: View>: View {
    @Environment(\.look) private var look
    let title: String
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        // The drawing gives way where there is no room for it above what can be pressed.
        ViewThatFits(in: .vertical) {
            content(isDrawn: true)
            content(isDrawn: false)
        }
    }

    private func content(isDrawn: Bool) -> some View {
        VStack(spacing: 10) {
            if isDrawn { BlankPart().foregroundStyle(.secondary) }
            Text(title).font(look.type.empty).accessibilityAddTraits(.isHeader)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) { actions }.padding(.top, 6)
        }
        .padding(20)
    }
}

/// Where the part and its three sizes will be.
private struct BlankPart: View {
    var body: some View {
        Canvas { context, _ in
            func at(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat) -> CGPoint { CGPoint(x: 130 + (x - y) * 0.866, y: 62 + (x + y) * 0.5 - z) }
            func line(_ points: [CGPoint], _ style: StrokeStyle) { context.stroke(Path { $0.addLines(points) }, with: .foreground, style: style) }
            /// A size's line, set off from the edge it is for and with a tick at each end.
            func mark(_ a: CGPoint, _ b: CGPoint, _ out: CGVector) {
                let solid = StrokeStyle(lineWidth: 2, lineCap: .round)
                let ends = [a, b].map { CGPoint(x: $0.x + out.dx * 14, y: $0.y + out.dy * 14) }
                line(ends, solid)
                for end in ends {
                    line([CGPoint(x: end.x - out.dx * 5, y: end.y - out.dy * 5), CGPoint(x: end.x + out.dx * 5, y: end.y + out.dy * 5)], solid)
                }
            }
            let (w, d, h) = (CGFloat(96), CGFloat(64), CGFloat(42))
            let dashed = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: [5, 5])
            line([at(0, 0, h), at(w, 0, h), at(w, d, h), at(0, d, h), at(0, 0, h)], dashed)
            line([at(0, d, h), at(0, d, 0), at(w, d, 0), at(w, 0, 0), at(w, 0, h)], dashed)
            line([at(w, d, h), at(w, d, 0)], dashed)
            mark(at(0, d, 0), at(w, d, 0), CGVector(dx: -0.5, dy: 0.866))
            mark(at(w, d, 0), at(w, 0, 0), CGVector(dx: 0.5, dy: 0.866))
            mark(at(w, 0, 0), at(w, 0, h), CGVector(dx: 1, dy: 0))
        }
        .frame(width: 260, height: 170)
        .accessibilityHidden(true)
    }
}
