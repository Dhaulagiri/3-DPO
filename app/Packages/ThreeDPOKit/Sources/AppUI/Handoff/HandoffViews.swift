import Core
import SwiftUI

/// What each filament of a print in several filaments takes: one row for each. A print in one
/// filament has its figures in the rows above.
struct FilamentRows: View {
    let summary: SliceSummary
    let units: DisplayUnits

    var body: some View {
        if summary.filaments.count > 1 {
            ForEach(summary.filaments, id: \.slot) { filament in
                LabeledContent {
                    Text("\(filament.gramsText) · \(units.filamentLengthText(metres: filament.metres))").monospacedDigit()
                } label: {
                    Label {
                        Text(filament.shortName)
                    } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(Color(hex: filament.colour) ?? .secondary)
                            .overlay { Image(systemName: "circle").foregroundStyle(.secondary) }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The print file is ready: the one button that takes it to Bambu Connect, and what will happen
/// when it is pressed.
struct HandoffRows: View {
    @Environment(\.look) private var look
    let file: PrintFile
    let setup: AppSetup
    @State private var outcome: AppSetup.Outcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text("Print file ready") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(look.colours.passed) }
            if setup.canHandOff {
                Button("Send to Bambu Connect") { outcome = setup.handOff(file) }
                    .buttonStyle(.borderedProminent).tint(look.colours.ownFill)
                    .accessibilityHint(expectation)
                Text(expectation).font(.caption).foregroundStyle(.secondary)
                if let outcome { OutcomeLine(outcome: outcome, name: file.name) }
            } else {
                Label("Bambu Connect was not found on this Mac, so the file cannot be handed to it.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                Text(ExternalTool.bambuConnect.howToGet).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(ExternalTool.bambuConnect.pageTitle) { setup.openPage(of: .bambuConnect) }
                    Button("Check Again") { setup.lookAgain() }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        // A new file has not been sent anywhere yet.
        .onChange(of: file) { outcome = nil }
    }

    private var expectation: String {
        setup.linksAreRecorded
            ? "This is a test launch. Bambu Connect will not open: the link is only recorded."
            : "Bambu Connect opens with this file. Nothing prints until you press Send there."
    }
}

private struct OutcomeLine: View {
    let outcome: AppSetup.Outcome
    let name: String

    var body: some View {
        switch outcome {
        case .opened: Label("Bambu Connect was asked to open “\(name)”. Look it over there, then press Send to print it.", systemImage: "arrow.up.forward.app").font(.callout)
        case .recorded: Label("The link for “\(name)” was recorded, not sent. Bambu Connect was not opened.", systemImage: "record.circle").font(.callout)
        case .notOpened: Label("Bambu Connect could not be opened. Open it once yourself, then try again.", systemImage: "exclamationmark.triangle").font(.callout)
        case .notRecorded: Label("The link could not be recorded. Bambu Connect was not opened.", systemImage: "exclamationmark.triangle").font(.callout)
        case .fileIsGone: Label("The print file is no longer there. Prepare it again.", systemImage: "exclamationmark.triangle").font(.callout)
        }
    }
}

extension FilamentUsage {
    /// "20.1 g". Grams in both systems, as `SliceSummary.gramsText`.
    var gramsText: String { String(format: "%.1f g", grams) }

    /// "Bambu PLA Basic" for "Bambu PLA Basic @BBL P2S".
    var shortName: String { name.firstRange(of: " @").map { String(name[..<$0.lowerBound]) } ?? name }
}

private extension Color {
    /// `#RRGGBB`, as the slicer writes a filament's colour.
    init?(hex: String?) {
        guard let hex, hex.count == 7, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(.sRGB, red: Double(value >> 16) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
}
