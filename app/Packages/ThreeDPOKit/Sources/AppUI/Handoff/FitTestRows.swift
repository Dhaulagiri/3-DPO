import AppKit
import Core
import SwiftUI

/// The fit test piece: a small print that tries one clearance of the design at several steps. It is
/// offered where the design has a clearance, sent by a button of its own, and once it has been sent the
/// user can say here which piece fitted, also when the design is opened again. The app cannot see the
/// printer, so nothing says that it was printed.
struct FitTestRows: View {
    let model: WindowModel
    private var state: DesignState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Fit test piece").fontWeight(.medium).accessibilityAddTraits(.isHeader)
            if let sent = model.sentFitTest { FitTestAnswer(model: model, sent: sent) }
            if state.isMakingFitTest {
                ProgressView("Making the fit test piece…").controlSize(.small)
            } else if let test = state.fitTest {
                ReadyFitTest(model: model, test: test)
            } else {
                if let problem = state.fitTestProblem {
                    Problem("The fit test piece could not be made. \(model.shown(problem))", symbol: "exclamationmark.triangle").font(.caption)
                    Button("Ask \(state.agent.displayName) to Fix It") { model.askToFixFitTest() }.disabled(state.parametersLocked)
                }
                if model.sentFitTest == nil {
                    Text("A small, quick print that tries the fit at five clearances, so you can find the right one before you print the whole design.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                MakeFitTestButton(model: model)
                if model.fitTestNeedsAgent {
                    Text("\(state.agent.displayName) works out the first one, which takes a request. After that the app makes them by itself.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One button, or a menu when there is more than one fit to try.
private struct MakeFitTestButton: View {
    let model: WindowModel

    var body: some View {
        Group {
            if model.state.clearances.count > 1 {
                Menu("Make a Fit Test Piece") {
                    ForEach(model.state.clearances) { clearance in Button("For \(clearance.label)") { model.makeFitTest(for: clearance.name) } }
                }
                .fixedSize()
            } else if let clearance = model.state.clearances.first {
                Button("Make a Fit Test Piece") { model.makeFitTest(for: clearance.name) }
            }
        }
        .disabled(model.state.parametersLocked)
    }
}

private struct ReadyFitTest: View {
    @Environment(\.look) private var look
    @Environment(\.colorScheme) private var scheme
    let model: WindowModel
    let test: FitTest
    private var units: DisplayUnits { model.state.units }
    private var setup: AppSetup { model.setup }
    private var outcome: AppSetup.Outcome? { model.handOff.flatMap { $0.file == test.printFile ? $0.outcome : nil } }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let data = scheme == .dark ? test.darkPicture ?? test.picture : test.picture, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: 72, height: 72)
                    .clipShape(.rect(cornerRadius: look.shape.picture))
                    .accessibilityLabel("Picture of the fit test piece")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("\(test.printFile.summary.timeText) · \(test.printFile.summary.gramsText)").monospacedDigit()
                Text(units.sizeText(millimetres: test.size)).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    .spoken(units.spokenSizeText(millimetres: test.size))
            }
        }
        FitTestClearances(name: model.fitTestName(test.parameter), clearances: test.clearances, units: units)
        if !test.how.isEmpty { Text(model.shown(test.how)).font(.callout) }
        if setup.canHandOff {
            Button("Send Fit Test Piece to Bambu Connect") { model.sendFitTest() }.accessibilityHint(expectation)
            Text(expectation).font(.caption).foregroundStyle(.secondary)
            if let outcome { OutcomeLine(outcome: outcome, name: test.printFile.name) }
        } else {
            Label("Bambu Connect was not found on this Mac, so the test piece cannot be handed to it.", systemImage: "exclamationmark.triangle").font(.caption)
        }
        FitTestCaveat()
    }

    private var expectation: String {
        setup.linksAreRecorded
            ? "This is a test launch. Bambu Connect will not open: the link is only recorded."
            : "This sends the test piece, not your design. Nothing prints until you press Send in Bambu Connect."
    }
}

/// How many dots stand for which clearance.
private struct FitTestClearances: View {
    let name: String
    let clearances: [Double]
    let units: DisplayUnits

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(name) on each side, by the raised dots").font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(clearances.indices, id: \.self) { place in
                    GridRow {
                        Text(String(repeating: "●", count: place + 1)).font(.caption2).foregroundStyle(.secondary)
                        Text(units.lengthText(millimetres: clearances[place])).font(.callout).monospacedDigit()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(FitTestRows.piece(place, clearances, units))
                }
            }
        }
    }
}

private struct FitTestCaveat: View {
    var body: some View {
        Text("Print it in the filament you will use for the design. Another filament, or another color of the same one, may fit differently.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// What the user says of the piece that was sent, and what came of it.
private struct FitTestAnswer: View {
    let model: WindowModel
    let sent: SentFitTest
    private var state: DesignState { model.state }
    private var name: String { model.fitTestName(sent.parameter) }

    var body: some View {
        if let answer = sent.answer, !model.answersFitTestAgain {
            Label(words(answer), systemImage: "note.text").font(.callout)
            switch answer {
            case .fits(let place):
                if let fitting = sent.result(of: .fits(place))?.clearance, model.canUse(fitting, for: sent.parameter) {
                    Button("Use \(state.units.lengthText(millimetres: fitting)) in the Design") { model.useClearance(fitting, for: sent.parameter) }
                        .disabled(state.parametersLocked)
                }
            case .allTooTight, .allTooLoose:
                if let middle = sent.nextMiddle {
                    if state.fitTest == nil, !state.isMakingFitTest {
                        Button(answer == .allTooTight ? "Make One with More Clearance" : "Make One with Less Clearance") {
                            model.makeFitTest(for: sent.parameter, around: middle)
                        }
                        .disabled(state.parametersLocked)
                    }
                } else {
                    Text("There is no smaller clearance to try. Tell \(state.agent.displayName) how loose it was, so the parts themselves can be changed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("Change Answer") { model.answersFitTestAgain = true }.buttonStyle(.link)
        } else {
            Text("Once the test piece you sent has printed, which one fits best?")
            HStack(spacing: 6) {
                ForEach(sent.clearances.indices, id: \.self) { place in
                    Button("\(place + 1)") { model.answerFitTest(.fits(place)) }
                        .help(FitTestRows.piece(place, sent.clearances, state.units))
                        .accessibilityLabel("\(FitTestRows.piece(place, sent.clearances, state.units)) fits best")
                }
            }
            HStack(spacing: 6) {
                Button("All Too Tight") { model.answerFitTest(.allTooTight) }
                Button("All Too Loose") { model.answerFitTest(.allTooLoose) }
            }
            Text("The number is how many raised dots the piece has. \(name) is then set to what it was made with, which you can undo. Claude and Codex are told how it fitted when they design for the same printer and nozzle.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let problem = model.setup.printNotes.problem { Label(problem, systemImage: "exclamationmark.triangle").font(.caption) }
    }

    private func words(_ answer: SentFitTest.Answer) -> String {
        func length(_ clearance: Double?) -> String { state.units.lengthText(millimetres: clearance ?? 0) }
        return switch answer {
        case .fits(let place): "The one with \(FitTestRows.piece(place, sent.clearances, state.units)) fits."
        case .allTooTight: "All were too tight, up to \(length(sent.clearances.last)) on each side."
        case .allTooLoose: "All were too loose, down to \(length(sent.clearances.first)) on each side."
        }
    }
}

extension FitTestRows {
    /// "3 dots, 0.008 in".
    static func piece(_ place: Int, _ clearances: [Double], _ units: DisplayUnits) -> String {
        "\(place + 1) \(place == 0 ? "dot" : "dots"), \(units.lengthText(millimetres: clearances[place]))"
    }
}

extension WindowModel {
    /// Whether the design has a fit to test. Beside an earlier iteration it is not offered: it would be
    /// a piece of another part than the one on screen.
    var showsFitTest: Bool { state.previewing == nil && state.hasPart && !state.clearances.isEmpty }

    /// The last fit test piece of this design that was sent, while the design still has the clearance.
    var sentFitTest: SentFitTest? {
        setup.printNotes.lastFitTest(of: state.designID).flatMap { sent in state.clearances.contains { $0.name == sent.parameter } ? sent : nil }
    }

    /// "Lid clearance" for `LID_CLEARANCE`.
    func fitTestName(_ parameter: String) -> String { Parameter(name: parameter, value: .number(0)).label }

    /// Whether an agent has first to say where the design's fit is.
    var fitTestNeedsAgent: Bool { !state.clearances.contains { $0.name == state.fitTestParameter } }

    /// Makes the piece if the design says how, and otherwise asks the agent to work that out.
    func makeFitTest(for parameter: String, around middle: Double? = nil) {
        guard !state.parametersLocked else { return }
        if state.fitTestParameter == parameter { return actions.makeFitTest(around: middle) }
        let range = middle.map { " Try clearances around \(state.units.lengthText(millimetres: $0))." } ?? ""
        askForFitTest("Make a fit test piece for \(fitTestName(parameter).lowercased()), so I can try the fit before I print the whole design.\(range)")
    }

    func askToFixFitTest() {
        guard !state.parametersLocked, let problem = state.fitTestProblem else { return }
        askForFitTest("The fit test piece could not be made. Fix it, and leave the design as it is. This was the reason: \(problem)")
    }

    /// An agent may change the part, so pins that were not sent are asked about first.
    private func askForFitTest(_ request: String) {
        changePart { [self] in
            layout.segment = .conversation
            actions.send(Prompt(request))
        }
    }

    /// Opens Bambu Connect with the test piece, when the user asks for it and at no other time.
    func sendFitTest() {
        guard let test = state.fitTest, setup.canHandOff else { return }
        let outcome = setup.handOff(test.printFile)
        handOff = (test.printFile, outcome)
        guard outcome == .opened, var print = SentPrint(test.printFile.summary, of: state) else { return }
        (print.design, print.clearances) = (test.printFile.name, [:])
        setup.printNotes.sent(SentFitTest(print: print, parameter: test.parameter, clearances: test.clearances), of: state.designID)
        answersFitTestAgain = false
    }

    /// Keeps the answer for later designs, and gives the design the clearance that fitted.
    func answerFitTest(_ answer: SentFitTest.Answer) {
        guard let sent = sentFitTest else { return }
        setup.printNotes.answer(answer, of: state.designID)
        answersFitTestAgain = false
        if case .fits = answer, let fitting = sent.result(of: answer)?.clearance, canUse(fitting, for: sent.parameter), !state.parametersLocked {
            useClearance(fitting, for: sent.parameter)
        } else {
            say("Answer kept.")
        }
    }

    /// Whether the design has another clearance than this one.
    func canUse(_ clearance: Double, for parameter: String) -> Bool {
        guard let found = state.clearances.first(where: { $0.name == parameter }) else { return false }
        return abs((state.value(of: found).number ?? 0) - clearance) > 0.0005
    }

    /// An ordinary change of a parameter: one iteration and one undo step.
    func useClearance(_ clearance: Double, for parameter: String) {
        changePart { [self] in
            actions.setParameter(parameter, to: .number(clearance))
            say("\(fitTestName(parameter)) is now \(state.units.lengthText(millimetres: clearance)).")
        }
    }
}
