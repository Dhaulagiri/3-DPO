import Core
import SwiftUI

// The places other packages fill. Each is already where it belongs in the window; the package
// that owns it builds its view in its own subfolder and changes the one body here to show it.
// The settings window's place is the Settings… menu item: see `SettingsPresenting`.

/// `Attribution/`: where an imported model came from and what its licence allows. It sits
/// in the Design segment and is shown only when the design has a source. The view returned here
/// is one or more form `Section`s.
struct SourcePlace: View {
    let source: SourceAttribution
    let model: WindowModel
    var body: some View { SourceSections(source: source, model: model) }
}

/// `Handoff/`: the print summary beyond the four figures, such as filament by filament. It
/// adds rows to the Print section, below the figures.
struct PrintSummaryPlace: View {
    let summary: SliceSummary
    let units: DisplayUnits
    var body: some View { FilamentRows(summary: summary, units: units) }
}

/// `Handoff/`: what to do with the sliced file, including Send to Bambu Connect. It sits at
/// the end of the Print section and is shown once the part on screen has been sliced.
struct PrintHandoffPlace: View {
    let model: WindowModel
    let file: PrintFile
    var body: some View { HandoffRows(model: model, file: file) }
}

/// `Handoff/`: a small print that tries the design's fit, and what the user says of it. It is in the
/// Print section, below the design's own file, while the design has a clearance.
struct FitTestPlace: View {
    let model: WindowModel
    var body: some View { if model.showsFitTest { FitTestRows(model: model) } }
}

/// `Handoff/`: how the last print that was sent came out, in the user's words. It is the last row of
/// the Print section, from when the design was first sent to Bambu Connect.
struct PrintNotePlace: View {
    let model: WindowModel
    var body: some View { if let print = model.sentPrint { PrintNoteRows(model: model, print: print) } }
}
