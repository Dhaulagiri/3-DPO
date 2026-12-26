import Core
import SwiftUI

/// The tabs of the Settings window, in order.
enum SettingsTab: String, CaseIterable {
    case general, printer, notes, agents, tools

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .printer: "printer"
        case .notes: "note.text"
        case .agents: "text.bubble"
        case .tools: "wrench.and.screwdriver"
        }
    }

    /// There can be more notes than a window is tall. Every other tab is as tall as what is in it.
    @MainActor private func scrolls(_ model: SettingsModel) -> Bool { self == .notes && model.setup.printNotes.notes.count > 3 }

    @MainActor @ViewBuilder func view(_ model: SettingsModel) -> some View {
        Form {
            switch self {
            case .general: GeneralSettings(model: model)
            case .printer: PrinterSection(model: model)
            case .notes: PrintNotesSettings(notes: model.setup.printNotes, units: model.units)
            case .agents: AgentSettings(setup: model.setup)
            case .tools: ToolSettings(setup: model.setup)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDisabled(!scrolls(model))
        .fixedSize(horizontal: false, vertical: !scrolls(model))
        .frame(height: scrolls(model) ? 520 : nil)
        .frame(width: 520)
    }
}

// MARK: General

private struct GeneralSettings: View {
    let model: SettingsModel

    var body: some View {
        Section {
            Picker("Units", selection: Binding { model.units } set: { model.choose($0) }) {
                Text("Imperial (inches, feet)").tag(DisplayUnits.imperial)
                Text("Metric (millimeters, meters)").tag(DisplayUnits.metric)
            }
            .pickerStyle(.radioGroup)
        } footer: {
            Note("How sizes and filament lengths are shown and typed. Filament weight is in grams either way. The design itself does not change.")
        }
    }
}

// MARK: Printer

private struct PrinterSection: View {
    let model: SettingsModel

    var body: some View {
        if let printer = model.printer {
            if let settings = printer.settings {
                Section {
                    choice("Printer", \.model, settings, from: model.catalogue?.models.map(\.name))
                    choice("Nozzle", \.nozzle, settings, from: machine(settings)?.nozzles) { "\($0) mm" }
                    choice("Plate", \.plate, settings, from: machine(settings)?.plates)
                    AMSPicker(slots: settings.amsSlots) { model.choose(amsSlots: $0) }
                } header: {
                    Text("Printer for “\(printer.design)”")
                }
                .disabled(printer.isBusy)
                Section {
                    choice("Filament", \.filament, settings, from: presets(settings)?.filaments)
                    choice("Process", \.process, settings, from: presets(settings)?.processes)
                    SupportsPicker(supports: settings.supports) { model.choose($0) }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if printer.isBusy { Note("An agent is working on this design. Its printer can be changed when it has finished.") }
                        if model.catalogue == nil { Note("The other choices come from Bambu Studio, which was not found or could not be read.") }
                        if settings.quality != .standard {
                            Note("This design’s Print Quality is \(settings.quality.title), which has a process of its own. The one above is used when it is Standard, which you can choose under Print in the Design tab.")
                        }
                        Note("Saved with this design, which is sliced again when you change something here. Other designs keep their own printer.")
                    }
                }
                .disabled(printer.isBusy)
            } else {
                Section {
                    Text("The printer settings saved with “\(printer.design)” are not complete, so it cannot be sliced.")
                    Button("Use \(PrinterSettings.usual.model) with \(PrinterSettings.usual.filament)") { model.useUsualPrinter() }
                        .disabled(printer.isBusy)
                }
            }
        } else {
            Section {
                Text("No design is open.")
            } footer: {
                Note("Each design keeps the printer, plate and filament it is sliced for. Open a design to change them.")
            }
        }
        if let account = model.setup.bambu { BambuAccountSection(model: account) }
    }

    private func machine(_ settings: PrinterSettings) -> PrinterCatalogue.Model? { model.catalogue?.model(settings.model) }
    private func presets(_ settings: PrinterSettings) -> PrinterCatalogue.Presets? { model.catalogue?.presets[settings.machine] }

    /// A pop-up with what Bambu Studio offers. What the design has now is always in it, even
    /// where Bambu Studio does not know it.
    private func choice(
        _ title: String, _ field: WritableKeyPath<PrinterSettings, String>, _ settings: PrinterSettings, from offered: [String]?,
        shown: @escaping (String) -> String = { $0 }
    ) -> some View {
        let now = settings[keyPath: field]
        let offered = offered ?? []
        return Picker(title, selection: Binding { now } set: { model.choose($0, for: field) }) {
            if !offered.contains(now) { Text(shown(now)).tag(now) }
            ForEach(offered, id: \.self) { Text(shown($0)).tag($0) }
        }
    }
}

/// How many filaments the printer can change between: four for each AMS it has.
private struct AMSPicker: View {
    let slots: Int
    let choose: (Int) -> Void
    private static let usual = [0, 4, 8, 12, 16]

    var body: some View {
        Picker("AMS slots", selection: Binding { slots } set: { if $0 != slots { choose($0) } }) {
            ForEach((Self.usual + [slots].filter { !Self.usual.contains($0) }).sorted(), id: \.self) { number in
                Text(number == 0 ? "None" : "\(number)").tag(number)
            }
        }
        .help("The AMS changes filament by itself. A part can have as many colors as it has slots, and one color without an AMS.")
    }
}

// MARK: Agents

private struct AgentSettings: View {
    let setup: AppSetup

    var body: some View {
        ForEach(AgentKind.allCases, id: \.self) { agent in
            Section(agent.tool.name) {
                ToolRow(tool: agent.tool, setup: setup, isTitled: false)
                if !setup.isMissing(agent.tool), let access = setup.access { AgentAccessView(agent: agent, setup: setup, model: access) }
                if !setup.isMissing(agent.tool), let models = setup.models { AgentModelView(agent: agent, models: models, access: setup.access) }
            }
        }
        Section {} footer: {
            VStack(alignment: .leading, spacing: 6) {
                Note("One agent is enough. 3-DPO runs the Claude Code or Codex you have installed, on this Mac and under your own account. What it does here counts against your plan with its maker, or is billed to your API key.")
                Note("A change of account applies to an agent when it next starts. A design whose agent is already running keeps the one it started with until the design is closed.")
            }
        }
    }
}

extension AgentKind {
    var tool: ExternalTool { self == .claude ? .claude : .codex }
}

// MARK: Tools

private struct ToolSettings: View {
    let setup: AppSetup

    var body: some View {
        if let problem = setup.problem {
            Section { StatusRow(symbol: "exclamationmark.triangle.fill", colour: \.attention, title: "The toolkit has a problem", detail: problem) }
        }
        ForEach([ExternalTool.python, .bambuStudio, .bambuConnect], id: \.self) { tool in
            Section { ToolRow(tool: tool, setup: setup) }
        }
        Section {
            Button("Check Again") { setup.lookAgain() }.frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

// MARK: rows

/// One program: that it was found and where, or what it is for and how to get it.
struct ToolRow: View {
    let tool: ExternalTool
    let setup: AppSetup
    var isTitled = true

    var body: some View {
        switch setup.report.tools[tool] {
        case .found(let url, let version):
            FoundRow(isTitled ? setup.name(tool) + (version.map { " \($0)" } ?? "") : "Installed", detail: Self.shown(url))
        case .missing(let lookedIn):
            VStack(alignment: .leading, spacing: 8) {
                StatusRow(symbol: "xmark.circle.fill", colour: \.failed, title: isTitled ? "\(setup.name(tool)) was not found" : "Not found", detail: tool.purpose)
                VStack(alignment: .leading, spacing: 6) {
                    GetProgram(tool: tool, setup: setup)
                    Note("Looked in \(lookedIn).")
                }
                .padding(.leading, StatusRow.indent)
            }
        case nil:
            StatusRow(symbol: "questionmark.circle", colour: nil, title: setup.name(tool), detail: "Not looked for yet.")
        }
    }

    /// The home folder as `~`.
    private static func shown(_ url: URL) -> String { (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath }
}

private struct FoundRow: View {
    let title: String
    let detail: String
    init(_ title: String, detail: String) { (self.title, self.detail) = (title, detail) }
    var body: some View { StatusRow(symbol: "checkmark.circle.fill", colour: \.passed, title: title, detail: detail) }
}

struct StatusRow: View {
    static let indent: CGFloat = 26
    @Environment(\.look) private var look
    let symbol: String
    /// Which of the look's status colours the symbol has. `nil` for one that is neither good nor bad.
    let colour: KeyPath<Look.Colours, Ink>?
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(colour.map { AnyShapeStyle(look.colours[keyPath: $0]) } ?? AnyShapeStyle(.secondary)).frame(width: Self.indent - 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}
