import AppIntents
import AppKit
import AppUI
import Core
import DesignDocument
import MeshImport
import Session
import UniformTypeIdentifiers

// What Shortcuts, Siri and Spotlight can have the app do. Nothing here sends anything to a
// printer or opens Bambu Connect: that is a click in the design's own window.

enum DesignIntentError: Error, CustomLocalizedStringResourceConvertible {
    case fileIsGone, noPart, noSuchFormat, isBusy, notYoursToShare(String), notPrepared(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .fileIsGone: "The design’s file is no longer there."
        case .noPart: "This design has no part yet."
        case .noSuchFormat: "This design’s part is not available in that format."
        case .isBusy: "The design is being worked on. Try again when it has finished."
        case .notYoursToShare(let reason): "\(reason)"
        case .notPrepared(let reason): "There is no print file: \(reason)"
        }
    }
}

extension DesignIntentError {
    /// The question that File > Export Model… and the Share menu ask first, where nobody can be
    /// asked: the action stops, and says why and where to go.
    @MainActor static func refuse(_ warning: SharingWarning?) throws {
        if let warning { throw notYoursToShare(warning.refusal) }
    }
}

struct OpenDesign: OpenIntent {
    static let title: LocalizedStringResource = "Open Design"
    static let description = IntentDescription("Opens a design in 3-DPO.")
    static let supportedModes: IntentModes = .foreground

    @IntentParameter(title: "Design") var target: DesignEntity

    @MainActor func perform() async throws -> some IntentResult {
        _ = try await Self.window(for: target)
        return .result()
    }

    /// The design's document with its window up.
    @MainActor static func window(for design: DesignEntity) async throws -> Document {
        let file = try await DesignEntity.file(of: design.id)
        let (document, _) = try await NSDocumentController.shared.openDocument(withContentsOf: file, display: true)
        guard let document = document as? Document else { throw DesignIntentError.fileIsGone }
        return document
    }
}

struct NewDesign: AppIntent {
    static let title: LocalizedStringResource = "New Design"
    static let description = IntentDescription("Starts a design with a description of the part in its prompt.")
    static let supportedModes: IntentModes = .foreground

    @IntentParameter(title: "Description", description: "What the part is, with the measurements that must fit.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @IntentParameter(title: "Send to Agent", description: "Sends the description at once to the agent you use in 3-DPO: your own Claude Code or Codex, under your own account and plan. When off, it waits in the prompt for you to send it.", default: false)
    var sends: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Start a design of \(\.$text)") { \.$sends }
    }

    @MainActor func perform() async throws -> some IntentResult {
        guard let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? Document else { throw DesignIntentError.noPart }
        if sends {
            document.session.send(Prompt(text))
        } else {
            document.designWindow?.startPrompt(with: text)
        }
        return .result()
    }
}

struct GetPrintFigures: AppIntent {
    static let title: LocalizedStringResource = "Get Print Figures"
    static let description = IntentDescription("Says how big a design’s part is and how long, and how much filament, it takes to print.",
                                               resultValueName: "Print Figures")

    @IntentParameter(title: "Design") var design: DesignEntity

    static var parameterSummary: some ParameterSummary { Summary("Get the print figures of \(\.$design)") }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        // Read again: the one that was passed in may have been looked up before the last change.
        let summary = try DesignSummary(contentsOf: await DesignEntity.file(of: design.id))
        guard summary.size != nil else { throw DesignIntentError.noPart }
        let line = summary.line(in: .saved()) + (summary.print == nil ? " · not sliced" : "")
        return .result(value: line, dialog: "\(summary.title): \(line)")
    }
}

enum PartFormatChoice: String, AppEnum {
    case step, stl, threeMF = "3mf"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Part Format"
    static let caseDisplayRepresentations: [PartFormatChoice: DisplayRepresentation] = [
        .step: DisplayRepresentation(title: "STEP", subtitle: "Exact, for another CAD program"),
        .stl: DisplayRepresentation(title: "STL", subtitle: "Triangles, for a slicer"),
        .threeMF: DisplayRepresentation(title: "3MF", subtitle: "Triangles in millimeters, for a slicer"),
    ]

    /// The file the part is read from. The 3MF is made from the STL.
    var file: DesignFile { self == .step ? .cadModel : .model }
}

struct ExportPart: AppIntent {
    static let title: LocalizedStringResource = "Export Part"
    static let description = IntentDescription("Gets the part of a design as a STEP, STL or 3MF file.", resultValueName: "Part")

    @IntentParameter(title: "Design") var design: DesignEntity
    @IntentParameter(title: "Format", default: .step) var format: PartFormatChoice

    static var parameterSummary: some ParameterSummary { Summary("Export the part of \(\.$design) as \(\.$format)") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let file = try await DesignEntity.file(of: design.id)
        let package = try DesignPackage(contentsOf: file)
        let source = package.sourceAttribution
        try await DesignIntentError.refuse(SharingWarning(source: source, terms: source.map { LicenceRules.terms(for: $0.licence) }))
        guard package.modelFile(.model) != nil else { throw DesignIntentError.noPart }
        guard let read = package.modelFile(format.file) else { throw DesignIntentError.noSuchFormat }
        let data = format == .threeMF ? try ThreeMF.file(fromSTL: read) : read
        let name = "\(file.deletingPathExtension().lastPathComponent).\(format.rawValue)"
        return .result(value: IntentFile(data: data, filename: name, type: UTType(filenameExtension: format.rawValue) ?? .data))
    }
}

struct GetPrintFile: AppIntent {
    static let title: LocalizedStringResource = "Get Print File"
    static let description = IntentDescription("""
        Opens a design, waits for it to be sliced and gets the print file. It does not send anything to the printer: \
        open the file in Bambu Connect, or use Send to Bambu Connect in the window.
        """, resultValueName: "Print File")
    static let supportedModes: IntentModes = .foreground

    @IntentParameter(title: "Design") var design: DesignEntity

    static var parameterSummary: some ParameterSummary { Summary("Get the print file of \(\.$design)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let document = try await OpenDesign.window(for: design)
        let session = document.session, state = session.state
        try DesignIntentError.refuse(SharingWarning(for: state))
        guard !state.isTurnRunning else { throw DesignIntentError.isBusy }
        // A design that has just been opened is built and sliced first.
        await session.idle()
        guard state.hasPart else { throw DesignIntentError.noPart }
        if state.split != nil { throw DesignIntentError.notPrepared("This design is cut into pieces, and each bed of them has a print file of its own. Get them in its window, under Files in the Design tab.") }
        guard let print = state.printFile else { throw DesignIntentError.notPrepared(state.activity.text) }
        let file = IntentFile(fileURL: print.file, filename: "\(print.name).gcode.3mf")
        return .result(value: file, dialog: "\(print.name) is ready to print: \(print.summary.figures(in: state.units))")
    }
}
