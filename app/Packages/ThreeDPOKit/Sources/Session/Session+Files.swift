import Core
import DesignDocument
import Foundation
import MeshImport

extension Session {
    // MARK: printing

    /// Offers the print file once the part on screen has been sliced as it is, so that Send to
    /// Bambu Connect can be pressed: the app's own copy, never the one the slicer left in the
    /// design's folder. Nothing here opens Bambu Connect or reaches a printer.
    ///
    /// `state.printFile` is for the part on screen and is taken away the moment that is no longer
    /// so: see `withdrawPrintFile`. A value still being changed, or a colour not yet saved, will
    /// make another part, so nothing is offered until it settles.
    func offerPrintFile() {
        if package.split != nil { return offerBedPrints() }
        guard state.printFile == nil, let sliced, let built, sliced.hash == built.hash, let report = built.report, !report.checksFailed,
              state.pendingValues.isEmpty || state.failedValue != nil, colourChange == nil, !isProjectChoiceDue else { return }
        state.printFile = PrintFile(file: sliced.result.file, name: state.title, summary: sliced.result.summary)
    }

    /// Takes back the offer of the print file: the part on screen is about to be another one, or
    /// to be sliced for another printer. It is offered again once the part has settled, and that
    /// costs a slice only if the part did change.
    func withdrawPrintFile() {
        if state.printFile != nil { state.printFile = nil }
        if !state.bedPrints.isEmpty { state.bedPrints = [] }
        dropLayers()
    }

    private func dropLayers() {
        layersRead?.cancel()
        layersRead = nil
        if state.layers != nil { state.layers = nil }
        if state.layersBed != nil { state.layersBed = nil }
    }

    public func readLayers(ofBed bed: Int) {
        guard let print = state.bedPrints.first(where: { $0.bed == bed }), !isClosed else { return }
        if state.layersBed != bed {
            dropLayers()
            state.layersBed = bed
        }
        readLayers(of: print.file)
    }

    /// Reads the layers of the print file, which takes a moment for a large print and holds up
    /// nothing else. They belong to that file: whatever takes it back takes them too.
    public func readLayers() {
        if let file = state.printFile, !isClosed { readLayers(of: file) }
    }

    private func readLayers(of file: PrintFile) {
        guard let engine else { return }
        if case .failed? = state.layers {} else if state.layers != nil { return }
        state.layers = .reading
        layersRead = Task { [weak self] in
            let outcome: LayersReading
            do {
                outcome = .ready(try await engine.layers(of: file.file))
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            // Cancelled when the print file is taken back, and another may have been offered since.
            guard let self, !Task.isCancelled else { return }
            layersRead = nil
            state.layers = outcome
        }
    }

    /// What is asked of the slicer has changed, though the code has not: a slice under way is for
    /// the settings before.
    func outdateSlice() {
        sliceGeneration += 1
        state.sliceIsCurrent = false
        withdrawPrintFile()
    }

    /// The printer this design is sliced for. `nil` if the document's `printer.toml` lacks
    /// something, which a design from an older app may.
    public var printer: PrinterSettings? { state.printer }

    public func setSupports(_ supports: Supports) {
        guard var settings = printer, !state.supportsAreTheDesigners else { return }
        settings.supports = supports
        setPrinter(settings)
    }

    /// Slices this design for another printer, plate, filament, process or supports from now on. The
    /// choice is written to the document's own `printer.toml`. Ignored during a turn.
    ///
    /// The part is built again, because its checks ask whether it fits the printer and whether
    /// anything holds up its overhangs, and then sliced. No iteration is recorded: the design has not changed.
    public func setPrinter(_ settings: PrinterSettings) {
        guard !state.isTurnRunning, !isClosed, settings != printer else { return }
        commitTweakNow()
        adopt(settings)
    }

    /// Saves the settings, and builds and slices with them.
    func adopt(_ settings: PrinterSettings) {
        keep(settings)
        work.add { [self] _ in
            await prepare()
            await stopSlicing()
            withdrawPrintFile()
            sliced = nil
            do {
                try folder.write(printerSettings: printerSettings())
            } catch {
                return fail("The printer’s settings could not be written to the design’s working folder: \(error.localizedDescription)", status: "The printer was not changed")
            }
            guard package.head != nil else { return rest() }
            await build(renderPreview: false, sameCode: true)
            if let built { attach(nil, to: built.hash) }
            await refreshColours()
            startSlice()
        }
    }

    /// Puts the settings in the document. What was sliced before is no longer what they ask for.
    private func keep(_ settings: PrinterSettings) {
        outdateSlice()
        package.setPrinterSettings(settings.written(into: printerSettings()))
        state.printer = settings
    }

    /// The same choice of supports, made by the agent for a user who asked it to. Runs inside a
    /// job, before a build. Returns what the agent is to be told if it could not be done.
    func setSupportsForAgent(_ supports: Supports) async -> String? {
        guard var settings = printer else { return "The design’s printer settings are not complete. The user has to choose a printer in Settings first." }
        guard settings.supports != supports else { return nil }
        settings.supports = supports
        if let problem = await keepForAgent(settings) { return problem }
        log(.note(Words.supports(supports, by: state.agent)))
        return nil
    }

    /// Saves settings the agent has changed, for the build that follows in the same job. Returns what
    /// the agent is to be told if it could not be done.
    func keepForAgent(_ settings: PrinterSettings) async -> String? {
        await stopSlicing()
        keep(settings)
        sliced = nil
        do {
            try folder.write(printerSettings: printerSettings())
        } catch {
            return "The printer’s settings could not be written: \(error.localizedDescription)"
        }
        return nil
    }

    /// An iteration's print figures, unless they are for a printer the design is no longer for.
    func figures(of iteration: Iteration) -> SliceSummary? {
        let asDesigned = projectChoice == .designers && importedHashes.contains(iteration.codeHash)
        // Where an object was cut is not in the iteration, so its figures are not known to be for these cuts.
        guard package.split == nil, let slice = iteration.metrics?.slice, slice.beds == nil, printer?.made(slice, asDesigned: asDesigned) ?? true else { return nil }
        return (slice.copies ?? 1) == record.copies && slice.others == printedOthers ? slice : nil
    }

    // MARK: model files

    /// Brings a model file in as the design's first iteration. The file is untrusted: the
    /// engine's worker only ever reads it. What it made of it is kept in the document, so that
    /// the design can be rebuilt without the original file.
    public func importModel(from file: URL) {
        guard !state.isTurnRunning else { return }
        commitTweakNow()
        work.add { [self] ticket in
            await prepare()
            endPreview()
            guard let engine, ticket.isCurrent else { return }
            // The design's code loads its model by a fixed name. A second model under that name
            // would change what the earlier iterations build.
            guard !package.sourceFileNames.contains(where: ImportedFiles.isModel) else {
                log(.note("This design already has an imported model, and nothing was changed. To work on another one, choose New in the File menu and drop it there."))
                return
            }
            await stopSlicing()
            state.pendingValues = [:]
            state.failedValue = nil
            let name = file.lastPathComponent
            let isFirst = package.history.isEmpty
            state.activity = Activity(.building, "Reading \(name)…")
            let imported: MeshImport
            do {
                imported = try await engine.importMesh(from: file)
            } catch {
                try? folder.write(code: package.code)
                return fail("\(name) could not be imported: \(error.localizedDescription)", status: "The model could not be imported")
            }
            guard let source = keepModel(imported, ticket: ticket) else { return }
            record.tweaked = false
            await build(renderPreview: false, showingWhole: true, asImported: true)
            guard await recordIteration(kind: .imported, summary: name, ticket: ticket) else { return }
            if isFirst {
                // It may become the document's file name, which cannot have a slash in it.
                let title = (source.title ?? file.deletingPathExtension().lastPathComponent).replacing("/", with: "-").prefix(80)
                if !title.isEmpty { onTitleSuggested?(String(title)) }
            }
            // In the toolkit's own form, which the window shows in the user's units.
            let size = imported.size.map { String(format: "%.2f", $0) }.joined(separator: " x ")
            log(.note("Imported a model of \(imported.triangles) triangles, \(size) mm. It has no CAD faces, so a click selects a point on its surface."))
            if let repair = imported.repair {
                log(.note(String(format: "The model was not a closed solid and was repaired. Its volume changed by %.1f%%.", repair.volumeChangePercent)))
            }
            if let percent = imported.scaledToFitPercent {
                log(.note(String(format: "The model is bigger than the printer can print, so it was scaled to %g%% of its size to fit.", percent)))
            }
            if let project = source.project, let note = Words.project(project) { log(.note(note)) }
            tellAgent("The user imported a model file, \(name). The design’s code now loads it as a mesh: see “Imported models” in AGENTS.md.")
            startSlice()
        }
    }

    /// Puts the files of the model that was just read into the document, and where it came from.
    /// `nil` if the ticket is no longer current, and then nothing is kept.
    private func keepModel(_ imported: MeshImport, ticket: SerialWork.Ticket) -> SourceAttribution? {
        guard ticket.isCurrent else { return nil }
        for stored in [ImportedFiles.mesh(plate: imported.plate), ImportedFiles.project] {
            let written = folder.design.folder.appending(path: ImportedFiles.path(of: stored))
            if let data = try? Data(contentsOf: written) { package.setSourceFile(data, named: stored) }
        }
        let source = ModelSource.attribution(for: imported)
        package.setSourceAttribution(source)
        showSource()
        return source
    }

    public func setSourcePageLink(_ link: String?) {
        let pasted = link?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let kept = SourceAttribution.pageLink(from: pasted)
        // Something that is not a page's address leaves the one there is alone.
        guard pasted.isEmpty || kept != nil else { return }
        var attribution = package.sourceAttribution ?? SourceAttribution()
        attribution.pageLink = kept
        guard attribution != package.sourceAttribution else { return }
        package.setSourceAttribution(attribution)
        showSource()
    }

    /// Shows where the model came from and what its licence allows.
    func showSource() {
        state.source = package.sourceAttribution
        state.sourceTerms = package.sourceAttribution.map { LicenceRules.terms(for: $0.licence) }
    }

    // MARK: plates

    /// Which plate of the imported project the part is. Plate 1 unless the code loads another.
    private var plate: Int { ImportedFiles.plate(loadedBy: package.code) }

    private func showPlates() {
        let plates = package.sourceAttribution?.project?.plates ?? []
        let choice = plates.count > 1 && package.sourceFileNames.contains(ImportedFiles.project) ? PlateChoice(plates: plates, current: plate) : nil
        if state.plateChoice != choice { state.plateChoice = choice }
    }

    /// The part becomes the objects on another plate of the project, as an iteration of its own.
    /// Whatever was changed in the part before is left in the earlier iterations.
    public func choosePlate(_ plate: Int) {
        guard !state.parametersLocked, !isClosed, let choice = state.plateChoice, choice.current != plate,
              choice.plates.contains(where: { $0.index == plate }) else { return }
        commitTweakNow()
        work.add { [self] ticket in
            await prepare()
            endPreview()
            guard let engine, ticket.isCurrent, let project = package.sourceFile(ImportedFiles.project) else { return }
            await stopSlicing()
            state.pendingValues = [:]
            state.failedValue = nil
            state.activity = Activity(.building, "Reading plate \(plate)…")
            let imported: MeshImport
            do {
                imported = try await engine.importMesh(from: try folder.keep(project: project), plate: plate)
            } catch {
                try? folder.write(code: package.code)
                return fail("Plate \(plate) could not be opened: \(error.localizedDescription)", status: "The plate could not be opened")
            }
            guard keepModel(imported, ticket: ticket) != nil else { return }
            record.tweaked = false
            await build(renderPreview: false, showingWhole: true, asImported: true)
            guard await recordIteration(kind: .imported, summary: Words.plate(plate, of: choice.plates), ticket: ticket) else { return }
            tellAgent("The user chose plate \(plate) of the imported project. The design’s code now loads the objects on that plate, from \(ImportedFiles.mesh(plate: plate)), and nothing else.")
            startSlice()
        }
    }

    // MARK: whose print settings

    /// The imported project, while the part is still exactly one plate of it as it came. A part
    /// that has been changed is not what the project would print.
    private var untouchedProject: ProjectInfo? {
        guard let built, importedHashes.contains(built.hash) else { return nil }
        return printableProject
    }

    private var printableProject: ProjectInfo? {
        guard let project = package.sourceAttribution?.project, package.sourceFileNames.contains(ImportedFiles.project) else { return nil }
        return project
    }

    /// The code of each plate as it was imported.
    private var importedHashes: Set<String> { Set(package.history.filter { $0.kind == .imported }.map(\.codeHash)) }

    /// The designer's settings are used unless they bring printer commands along, and then only
    /// once the user has said so. They are for the plate as the designer laid it out, so several
    /// copies are printed with the app's, and so is a bed shared with other designs or an object in pieces; what the user
    /// chose counts again when it is by itself.
    private var projectChoice: ProjectSettings? {
        printableProject.flatMap { record.copies > 1 || !package.added.isEmpty || package.split != nil ? .apps : record.projectSettings ?? ($0.layerCommands == 0 ? .designers : nil) }
    }

    func showProjectPrint() {
        showPlates()
        let project = untouchedProject
        let print = project.map { ProjectPrint(layerCommands: $0.layerCommands, choice: projectChoice) }
        if state.projectPrint != print { state.projectPrint = print }
        let slots = print?.choice == .designers ? project.map(slots(of:)) ?? [] : []
        if state.projectSlots != slots { state.projectSlots = slots }
    }

    /// The project's filament slots that the part is printed in, as its last slice found them, and
    /// all of them before it has been sliced.
    private func slots(of project: ProjectInfo) -> [ProjectSlot] {
        let used = slotsSliced.flatMap { $0.hash == built?.hash ? $0.slots : nil }
        return project.filaments.filter { used?.contains($0.slot) ?? true }.map {
            ProjectSlot(slot: $0.slot, filament: $0.name, designColour: $0.colour, choice: record.projectSlots[$0.slot] ?? BodyChoice())
        }
    }

    /// Nothing is sliced while this is so.
    var isProjectChoiceDue: Bool { state.projectPrint.map { $0.choice == nil } ?? false }

    /// The part is built again, because whose supports it is printed with decides whether its
    /// overhangs are held up, and then sliced.
    public func chooseProjectSettings(_ settings: ProjectSettings) {
        guard !state.isTurnRunning, !isClosed, let print = state.projectPrint, print.choice != settings, record.copies == 1, package.added.isEmpty, package.split == nil else { return }
        commitTweakNow()
        record.projectSettings = settings
        showProjectPrint()
        outdateSlice()
        work.add { [self] _ in
            await prepare()
            await stopSlicing()
            sliced = nil
            await build(renderPreview: false, sameCode: true)
            if let built { attach(nil, to: built.hash) }
            startSlice()
        }
    }

    /// Whether the part with this code is sliced with an imported project's own settings.
    func isPrintedAsDesigned(_ hash: String) -> Bool { projectChoice == .designers && importedHashes.contains(hash) }

    /// The project that the part with this code is sliced from as its designer set it up, written
    /// out for the build to read the designer's supports from. `nil` while it is sliced with
    /// 3-DPO's own settings. If the project cannot be written out, the slice says so.
    func designersProject(for hash: String, asImported: Bool) -> URL? {
        guard projectChoice == .designers, asImported || importedHashes.contains(hash),
              let project = package.sourceFile(ImportedFiles.project) else { return nil }
        return try? folder.keep(project: project)
    }

    /// What to slice. A project is written out from the document each time: the copy in the
    /// design's folder is where the agent and the design's code can change it.
    func sliceRequest() throws -> SliceRequest {
        guard state.projectPrint?.choice == .designers, let project = package.sourceFile(ImportedFiles.project) else {
            let others = try slicedWith()
            return SliceRequest(copies: record.copies, others: others, title: others.isEmpty ? nil : state.title)
        }
        // Only for slots the project has, and colours the toolkit takes.
        let slots = Set(printableProject?.filaments.map(\.slot) ?? [])
        let chosen = record.projectSlots.filter { slots.contains($0.key) }
        return SliceRequest(
            source: .project(try folder.keep(project: project)), plate: plate,
            filamentForSlot: chosen.compactMapValues(\.filament),
            colourForSlot: chosen.compactMapValues { $0.colour?.wholeMatch(of: /#[0-9A-F]{6}/) != nil ? $0.colour : nil })
    }
}
