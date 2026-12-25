import AppIntents
import AppKit
import AppUI
import Core
import DesignDocument

/// Runs the app's intents in a scripted launch the way Shortcuts would, and writes down what each
/// gave. It goes on from `ScriptedRun`, which makes the part. With `THREEDPO_SCRIPTED` and its
/// prompt set, and this as well:
///
///     THREEDPO_SCRIPTED_INTENTS   a folder for the design's file and the report, `intents.json`
///
/// Nothing is added to Spotlight or to Shortcuts by it, and it does nothing in an ordinary launch.
@MainActor
enum ScriptedIntents {
    static func startIfAsked() {
        guard AppEnvironment.shared.isScripted, let path = ProcessInfo.processInfo.environment["THREEDPO_SCRIPTED_INTENTS"], !path.isEmpty else { return }
        let folder = URL(filePath: path)
        Task {
            let seen = await run(in: folder)
            let data = try? JSONSerialization.data(withJSONObject: seen, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try? data?.write(to: folder.appending(component: "intents.json"))
        }
    }

    private static func run(in folder: URL) async -> [String: Any] {
        var seen: [String: Any] = [:]
        func attempt(_ name: String, _ body: () async throws -> Any) async {
            do { seen[name] = try await body() } catch { seen[name] = "failed: \((error as? DesignIntentError).map { String(localized: $0.localizedStringResource) } ?? String(describing: error))" }
        }
        guard await WindowDriver.wait(for: { NSDocumentController.shared.documents.first is Document && !ScriptedRun.isRunning }),
              let document = NSDocumentController.shared.documents.first as? Document else { return ["error": "no design"] }
        await document.session.idle()
        let file = folder.appending(component: "Block.3dpo")
        await attempt("save") {
            try await document.save(to: file, ofType: DocumentType.typeIdentifier, for: .saveAsOperation)
            return true
        }
        // The new name reaches the window a moment later.
        _ = await WindowDriver.wait(.seconds(5)) { annotated(document) != nil }
        seen["windowIsAnnotated"] = annotated(document) ?? "no"

        guard let design = try? DesignEntity(file) else { seen["error"] = "no entity"; return seen }
        await attempt("entity") {
            let found = try await DesignQuery().entities(for: [design.id])
            return found.map { [$0.name, $0.size, $0.printTime?.description ?? "", $0.filament?.description ?? "", "\($0.iterations)",
                                $0.attributeSet.title ?? "", $0.attributeSet.contentDescription ?? ""] }
        }
        await attempt("suggestions") { try await DesignQuery().suggestedEntities().count }
        await attempt("figures") {
            let intent = GetPrintFigures()
            intent.design = design
            return try await intent.perform().value ?? ""
        }
        for format in [PartFormatChoice.stl, .threeMF, .step] {
            await attempt("export \(format.rawValue)") {
                let intent = ExportPart()
                (intent.design, intent.format) = (design, format)
                let file = try await intent.perform().value
                return "\(file?.filename ?? ""): \(file?.data.count ?? 0) bytes"
            }
        }
        await attempt("prepare print file") {
            let intent = PreparePrintFile()
            intent.design = design
            return try await intent.perform().value?.filename ?? ""
        }
        // A model whose licence nobody knows. Both of these have to refuse.
        let model = folder.appending(component: "Someone.stl"), theirs = folder.appending(component: "Someone.3dpo")
        try? Data(ScriptedFiles.pyramid.utf8).write(to: model)
        await attempt("someone else’s model") {
            guard let new = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? Document else { return "no design" }
            new.session.importModel(from: model)
            await new.session.idle()
            try await new.save(to: theirs, ofType: DocumentType.typeIdentifier, for: .saveAsOperation)
            return new.session.state.hasPart
        }
        await attempt("export someone else’s") {
            let intent = ExportPart()
            (intent.design, intent.format) = (try DesignEntity(theirs), .stl)
            return try await intent.perform().value?.filename ?? ""
        }
        await attempt("prepare someone else’s") {
            let intent = PreparePrintFile()
            intent.design = try DesignEntity(theirs)
            return try await intent.perform().value?.filename ?? ""
        }
        await attempt("open") {
            let intent = OpenDesign()
            intent.target = design
            _ = try await intent.perform()
            return NSDocumentController.shared.documents.count
        }
        await attempt("new design") {
            let intent = NewDesign()
            (intent.text, intent.sends) = ("A hook for a 1 in desk edge.", false)
            _ = try await intent.perform()
            let new = NSDocumentController.shared.documents.last as? Document
            _ = await WindowDriver.wait(.seconds(5)) { new.flatMap(prompt) == intent.text }
            return ["prompt": new.flatMap(prompt) ?? "", "wasSent": new?.session.state.transcript.isEmpty == false]
        }
        seen["links"] = (AppEnvironment.shared.recordedLinks ?? []).map(\.absoluteString)
        return seen
    }

    private static func annotated(_ document: Document) -> String? {
        document.designWindow?.window?.contentView?.appEntityIdentifier.map { String(describing: $0).contains("DesignEntity") ? "as a design" : "\($0)" }
    }

    private static func prompt(_ document: Document) -> String? {
        document.designWindow?.window.map(WindowDriver.init)?.controls.first { $0.identifier == "prompt" }
            .flatMap { ($0.element as? NSTextView)?.string }
    }
}
