import Core
import SwiftUI

/// What each filament of a print in several filaments takes: one row for each. A print in one
/// filament has its figures in the rows above.
struct FilamentRows: View {
    let summary: SliceSummary

    var body: some View {
        if summary.filaments.count > 1 {
            ForEach(summary.filaments, id: \.slot) { filament in
                LabeledContent {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(filament.gramsText)
                        if let wasted = filament.wastedGrams, wasted > 0 {
                            Text("\(String(format: "%.1f g", wasted)) purged").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .monospacedDigit()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Swatch(hex: filament.colour).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ColorName.of(filament.colour))
                            Text(filament.shortName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let changes = summary.filamentChanges, let wasted = summary.wastedGrams {
                FigureCells(figures: [("Color changes", "\(changes)"), ("Purged", String(format: "%.1f g", wasted)), ("In the part", String(format: "%.1f g", max(summary.grams - wasted, 0)))])
            }
            if let sentence = summary.purgeSentence { Text(sentence).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// The print file: the one button that takes it to Bambu Connect, and what will happen when it is
/// pressed. While the file is being made all of it stays where it is, and the button waits.
struct HandoffRows: View {
    @Environment(\.look) private var look
    let model: WindowModel
    let file: PrintFile?
    private var summary: SliceSummary? { file?.summary ?? model.state.sliceSummary }
    private var setup: AppSetup { model.setup }
    /// A new file has not been sent anywhere yet.
    private var outcome: AppSetup.Outcome? { model.handOff.flatMap { $0.file == file ? $0.outcome : nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if file != nil {
                Label { Text("Print file ready") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.colours.passed) }
            } else {
                Label("Print file not ready yet", systemImage: "clock.fill").foregroundStyle(.secondary)
            }
            if setup.canHandOff {
                Button(Command.sendToBambuConnect.title) { model.sendToBambuConnect() }
                    .buttonStyle(.borderedProminent).tint(look.colours.ownFill)
                    .accessibilityHint(HandoffWords.expectation(setup))
                    .disabled(file == nil)
                HandoffNote(model: model, isReady: file != nil)
                if let summary, summary.filaments.count > 1 {
                    Text("In Bambu Connect, match each color to its AMS slot when you send it.").font(.caption).foregroundStyle(.secondary)
                }
                if let file, let outcome { OutcomeLine(outcome: outcome, name: file.name) }
            } else {
                ConnectMissing(setup: setup)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What will happen when a print file is sent, or that the figures are not this part's yet. The first
/// keeps its lines while the second is in its place.
struct HandoffNote: View {
    let model: WindowModel
    let isReady: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(HandoffWords.expectation(model.setup)).opacity(isReady ? 1 : 0).accessibilityHidden(!isReady)
            if !isReady {
                Text(model.state.sliceSummary == nil ? "Print time and filament appear after every change." : "The figures above are from before the last change.")
            }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// What will happen when a print file is sent.
enum HandoffWords {
    @MainActor static func expectation(_ setup: AppSetup) -> String {
        setup.linksAreRecorded
            ? "This is a test launch. Bambu Connect will not open: the link is only recorded."
            : "Bambu Connect opens with this file. Nothing prints until you press Send there."
    }
}

/// There is no Bambu Connect to hand a file to, and how to get it.
struct ConnectMissing: View {
    let setup: AppSetup

    var body: some View {
        Label("Bambu Connect was not found on this Mac, so the file cannot be handed to it.", systemImage: "exclamationmark.triangle")
            .font(.callout)
        Text(ExternalTool.bambuConnect.howToGet).font(.caption).foregroundStyle(.secondary)
        HStack {
            Button(ExternalTool.bambuConnect.pageTitle) { setup.openPage(of: .bambuConnect) }
            Button("Check Again") { setup.lookAgain() }
        }
    }
}

struct OutcomeLine: View {
    let outcome: AppSetup.Outcome
    let name: String

    var body: some View {
        switch outcome {
        case .opened: Label("Bambu Connect was asked to open “\(name)”. Look it over there, then press Send to print it.", systemImage: "arrow.up.forward.app").font(.callout)
        case .recorded: Label("The link for “\(name)” was recorded, not sent. Bambu Connect was not opened.", systemImage: "record.circle").font(.callout)
        case .notOpened: Label("Bambu Connect could not be opened. Open it once yourself, then try again.", systemImage: "exclamationmark.triangle").font(.callout)
        case .notRecorded: Label("The link could not be recorded. Bambu Connect was not opened.", systemImage: "exclamationmark.triangle").font(.callout)
        case .fileIsGone: Label("The print file is no longer there. Close the design and open it again to make a new one.", systemImage: "exclamationmark.triangle").font(.callout)
        }
    }
}

extension FilamentUsage {
    /// "20.1 g". Grams in both systems, as `SliceSummary.gramsText`.
    var gramsText: String { String(format: "%.1f g", grams) }
}
