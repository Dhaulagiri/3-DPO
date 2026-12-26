import AppKit
@testable import AppUI
import Core
import SwiftUI
import TestSupport
import Testing

/// The look's own promises: what can be read on what, and what a stronger contrast changes.
@MainActor @Suite struct LookTests {
    private let colours = Look.standard.colours

    private func shown(_ ink: Ink, _ scheme: ColorScheme, _ contrast: ColorSchemeContrast = .standard) -> SIMD3<Double> {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        environment._colorSchemeContrast = contrast
        let colour = ink.resolve(in: environment).resolve(in: environment)
        return SIMD3(Double(colour.linearRed), Double(colour.linearGreen), Double(colour.linearBlue))
    }

    /// The contrast of two colours as WCAG counts it, from 1 to 21.
    private func ratio(_ one: SIMD3<Double>, _ other: SIMD3<Double>) -> Double {
        let light = [one, other].map { ($0 * SIMD3(0.2126, 0.7152, 0.0722)).sum() + 0.05 }
        return light.max()! / light.min()!
    }

    @Test(arguments: [ColorScheme.light, .dark], [ColorSchemeContrast.standard, .increased])
    func whatIsWrittenCanBeRead(scheme: ColorScheme, contrast: ColorSchemeContrast) {
        func shown(_ ink: Ink) -> SIMD3<Double> { self.shown(ink, scheme, contrast) }
        #expect(ratio(shown(colours.ownFill), SIMD3(1, 1, 1)) >= 4.5, "white words on the app's orange")
        #expect(ratio(shown(colours.message), shown(colours.messageText)) >= 7)
        for ground in [colours.panel, colours.card, colours.prompt, colours.caption] {
            #expect(ratio(shown(colours.own), shown(ground)) >= 4.5)
            for status in [colours.passed, colours.attention, colours.failed] { #expect(ratio(shown(status), shown(ground)) >= 3) }
        }
        #expect(ratio(shown(colours.promptBorder), shown(colours.panel)) >= 3)
        #expect(ratio(shown(colours.captionBorder), shown(colours.caption)) >= (contrast == .increased ? 15 : 4.5))
    }

    /// That the setting itself gets this far is for a person to see: a window cannot be given it.
    @Test func moreContrastIsBlackAndWhite() {
        for (scheme, ground) in [(ColorScheme.light, 1.0), (.dark, 0)] {
            for ink in [colours.panel, colours.card, colours.prompt, colours.caption] { #expect(shown(ink, scheme, .increased) == SIMD3(repeating: ground)) }
            for ink in [colours.cardBorder, colours.promptBorder, colours.captionBorder] { #expect(shown(ink, scheme, .increased) == SIMD3(repeating: 1 - ground)) }
        }
    }

    // MARK: why a part did not build

    @Test(arguments: [
        ("ValueError: Failed creating a fillet with radius of 5, try a smaller value or use max_fillet() to find the largest valid fillet radius", "A rounded edge is too large for the part around it."),
        ("SyntaxError: '(' was never closed (part.py, line 2)", "There is a mistake in the design’s code."),
        ("ModuleNotFoundError: No module named 'nothing_of_the_kind'", "There is a mistake in the design’s code."),
        ("StdFail_NotDone: BRep_API: command not done", "The design’s code did not make a part."),
        ("ValueError: gp_Dir() - input vector has zero norm", "The design’s code did not make a part."),
        ("DesignError: The design made no solid.", "The design made no solid."),
        ("ValueError: the wall is thicker than the tray is tall", "The wall is thicker than the tray is tall."),
        ("DesignError: The part would be 300 x 10 x 5 mm, too big for the printer’s 256 x 256 x 256 mm build volume. Make it smaller.",
         "The part would be 300 x 10 x 5 mm, too big for the printer’s 256 x 256 x 256 mm build volume. Make it smaller."),
    ])
    func aBuildThatFailsIsExplainedInASentence(message: String, sentence: String) {
        let problem = BuildProblem(message)
        #expect(problem.sentence == sentence)
        #expect(problem.raw == message, "what the engine said is still there to be read")
    }

    @Test func whatIsAlreadyASentenceHasNothingBehindIt() {
        for message in ["The design did not finish building within 60 seconds, so it was stopped.", "the dividers leave no room for compartments"] {
            #expect(BuildProblem(message).raw == nil && BuildProblem(message).sentence.lowercased().hasPrefix(message.lowercased()))
        }
    }

    @Test func theEnginesWordsAreShownOnRequest() async throws {
        let state = DesignFixtures.empty()
        state.buildError = "ValueError: Failed creating a fillet with radius of 5, try max_fillet()"
        let window = await TestWindow(state)
        func names() -> [String] { window.accessibleElements().map(\.name) }
        #expect(names().contains("A rounded edge is too large for the part around it."))
        #expect(!names().contains { $0.contains("max_fillet") })
        #expect(Controls.press("Details", in: window.window))
        await window.settle()
        #expect(names().contains { $0.contains("max_fillet") })
        #expect(Controls.press("Ask for a Fix", in: window.window))
        #expect(window.model.draft.contains("did not build") && window.actions.calls.isEmpty, "it is for the user to send")
    }

    // MARK: the conversation

    @Test func whatTheAgentDidInARowIsOneEntryAndWhatFailedIsNot() {
        func step(_ state: ToolActivity.State) -> TranscriptItem {
            TranscriptItem(.activity(ToolActivity(toolID: UUID().uuidString, tool: "Read", running: "Reading", done: "Read", state: state)))
        }
        let items = [step(.ok), step(.ok), step(.failed), step(.ok), TranscriptItem(.note("Changed")), step(.ok), step(.running)]
        let counts = TranscriptEntry.entries(of: items).map { if case .steps(let steps) = $0 { steps.count } else { 0 } }
        #expect(counts == [2, 0, 1, 0, 1, 0])
    }

    @Test func eachTurnSaysHowLongItTookAndTheLatestSaysTheTotal() {
        let items = [TranscriptItem(.note("One"), worked: 130), TranscriptItem(.note("Stopped."), worked: 0.2), TranscriptItem(.note("Two"), worked: 8)]
        let times = TranscriptEntry.entries(of: items).compactMap { if case .time(_, let worked, let total) = $0 { [worked, total ?? 0] } else { nil } }
        #expect(times == [[130, 0], [8, 138.2 - 0.2]])
        #expect(WorkClock.words(130) == "2 min 10 s")
        #expect(WorkClock.words(3870) == "1 h 4 min")
        #expect(WorkClock.count(42) == "0:42")
        #expect(WorkClock.count(3723) == "1:02:03")
    }
}
