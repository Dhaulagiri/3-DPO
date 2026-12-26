import Core
import SwiftUI

/// Everything the Design segment says about an imported model: where it came from, whose print
/// settings it is sliced with, and the changes the app can make to it without an agent.
struct SourceSections: View {
    let source: SourceAttribution
    let model: WindowModel

    var body: some View {
        let print = model.state.projectPrint
        // A question that is holding up the slice comes first.
        if let print, print.choice == nil { ProjectPrintSection(print: print, model: model) }
        SourceSection(source: source, model: model)
        if let plates = model.state.plateChoice { PlateSection(choice: plates, model: model) }
        if let print, print.choice != nil { ProjectPrintSection(print: print, model: model) }
        if model.state.isPlainMesh { ChangeModelSection(model: model) }
    }
}

private struct SourceSection: View {
    @Environment(\.look) private var look
    let source: SourceAttribution
    let model: WindowModel
    @State private var showsDescription = false
    private var words: LicenceWords { LicenceWords(source: source, terms: model.state.sourceTerms) }

    var body: some View {
        FoldingSection(model: model, id: "source", title: "Source", summary: words.name) {
            // The file's own words are shown letter by letter: no markup and no links in them work.
            if let title = source.title { row("Title", title) }
            if let designer = source.designer { row("Designer", designer) }
            if let author = source.profileAuthor, author != source.designer { row("Print profile by", author) }
            if source.title == nil, source.designer == nil {
                Text("This file does not say who made it.").font(.callout).foregroundStyle(.secondary)
            }
            row("License", words.name)
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(words.lines, id: \.self) { Text(verbatim: $0).fixedSize(horizontal: false, vertical: true) }
                }
            } icon: {
                if words.terms.allowsSharingRemix {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(look.colours.passed)
                } else {
                    Image(systemName: "hand.raised.fill").foregroundStyle(look.colours.attention)
                }
            }
            .font(.callout)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(words.lines.joined(separator: " "))
            PageLinkRow(source: source, model: model)
            if let description = source.descriptionText {
                DisclosureRow(title: Text("Description"), isOpen: $showsDescription)
                if showsDescription {
                    Text(verbatim: description).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        LabeledContent(name) { Text(verbatim: value).textSelection(.enabled) }
    }
}

/// The model's page, which no file says and the user may paste. It is opened only by a click, in
/// the user's own browser; the app never asks for the page itself.
private struct PageLinkRow: View {
    let source: SourceAttribution
    let model: WindowModel
    @State private var pasted = ""
    /// What was entered and is not a web address, for as long as the field still says it.
    @State private var refused: String?

    var body: some View {
        if let page = source.pageURL {
            HStack {
                Button { model.links?.open(page) } label: {
                    Text(verbatim: page.absoluteString).lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.link)
                .help("Open \(page.absoluteString) in your browser")
                .accessibilityLabel("Open the model’s page")
                Spacer()
                Button("Remove") { model.actions.setSourcePageLink(nil) }
                    .controlSize(.small).accessibilityLabel("Remove the page link")
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    TextField("Page link", text: $pasted, prompt: Text("Paste the model’s page link"))
                        .labelsHidden().textFieldStyle(.roundedBorder).onSubmit(keep)
                    Button("Add", action: keep).disabled(pasted.isEmpty).accessibilityLabel("Add the page link")
                }
                if let refused, refused == pasted {
                    Problem("That is not the address of a web page.", symbol: "exclamationmark.triangle.fill").font(.caption)
                }
            }
        }
    }

    private func keep() {
        guard let link = SourceAttribution.pageLink(from: pasted) else {
            refused = pasted.isEmpty ? nil : pasted
            return
        }
        model.actions.setSourcePageLink(link)
        pasted = ""
    }
}

/// Which plate of a project with several the part is. Taking another is an iteration.
private struct PlateSection: View {
    let choice: PlateChoice
    let model: WindowModel

    var body: some View {
        FoldingSection(model: model, id: "plate", title: "Plate", summary: choice.plates.first { $0.index == choice.current }.map(Self.name)) {
            Group {
                    Picker("Plate", selection: Binding(get: { choice.current }, set: { model.actions.choosePlate($0) })) {
                        ForEach(choice.plates, id: \.index) { plate in
                            Text(verbatim: Self.name(of: plate)).tag(plate.index)
                        }
                    }
                    Text("The part is the objects on one plate of the project. Choosing another plate replaces it, and Undo brings this one back.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(model.state.parametersLocked)
        }
    }

    /// The plate's name is the designer's and is shown as it is.
    static func name(of plate: ProjectPlate) -> String {
        let objects = "\(plate.objects) \(plate.objects == 1 ? "object" : "objects")"
        guard let name = plate.name, !name.isEmpty else { return "Plate \(plate.index), \(objects)" }
        return "Plate \(plate.index): \(name), \(objects)"
    }
}

/// Whose settings an imported project is sliced with. While there are printer commands in it that
/// the user has not been asked about, this is where they are asked.
private struct ProjectPrintSection: View {
    @Environment(\.look) private var look
    let print: ProjectPrint
    let model: WindowModel

    var body: some View {
        FoldingSection(model: model, id: "print-settings", title: "Print Settings", problem: print.choice == nil ? "not chosen" : nil) {
            Group {
                    if print.layerCommands > 0 {
                        Label {
                            Text("This project includes printer commands its designer added at certain layers, in \(print.layerCommands) \(print.layerCommands == 1 ? "place" : "places"): a pause, a change of filament or G-code of their own. 3-DPO has not checked what they do.")
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(look.colours.caution).accessibilityLabel("Warning")
                        }
                        .font(.callout)
                    }
                    if let choice = print.choice {
                        Picker("Slice with", selection: Binding(get: { choice }, set: { model.actions.chooseProjectSettings($0) })) {
                            Text(print.layerCommands > 0 ? "Designer’s settings and commands" : "Designer’s settings").tag(ProjectSettings.designers)
                            Text("3-DPO’s own settings").tag(ProjectSettings.apps)
                        }
                        .disabled(model.state.copies > 1)
                    } else {
                        Text("Nothing is sliced until you choose.").font(.callout)
                        Button("Go Ahead with the Designer’s Commands") { model.actions.chooseProjectSettings(.designers) }
                        Button("Slice the Shape Alone") { model.actions.chooseProjectSettings(.apps) }
                    }
                    Text("The designer’s settings are for one copy of the model as it came. Once you change it or print more copies, it is sliced with 3-DPO’s own.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(model.state.parametersLocked)
        }
    }
}
