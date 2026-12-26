import Core
import CryptoKit
import DesignDocument
import Foundation
import MeshImport

// The other saved designs that are printed on the same bed as this one, in one print file.
//
// One print has one printer, plate, print quality and choice of supports: this design's, for
// everything. An added design keeps what is its own, which is what it is printed in, by body, and
// how many of it there are. A print quality is mostly its layer height, which one print cannot
// have two of, so none of it stays with the added design.
//
// What is added is a copy, taken when it is added: the document keeps the meshes and the colours
// and nothing else of the other design, and never reads the other document again by itself. When
// that document can be found and has changed, the user is told and may take it again.
extension Session {
    // MARK: DesignActions

    public func printWith(_ document: URL) {
        guard state.canPrintWith, !isClosed else { return }
        commitTweakNow()
        let name = Self.name(of: document)
        state.addProblem = nil
        state.adding = name
        work.add { [self] ticket in await take(from: document, named: name, inPlaceOf: nil, ticket) }
    }

    public func setCount(_ count: Int, ofAdded id: AddedDesign.ID) {
        var designs = package.added
        guard !state.parametersLocked, !isClosed, package.split == nil, (1...CopyPlacement.most).contains(count),
              let index = designs.firstIndex(where: { $0.id == id }), designs[index].count != count else { return }
        designs[index].count = count
        change(to: designs, as: "Change Count")
    }

    public func removeFromPrint(_ id: AddedDesign.ID) {
        guard !state.parametersLocked, !isClosed, package.split == nil, package.added.contains(where: { $0.id == id }) else { return }
        change(to: package.added.filter { $0.id != id }, as: "Remove from Print")
    }

    public func updateAdded(_ id: AddedDesign.ID) {
        guard state.canPrintWith, !isClosed, state.changedOriginals.contains(id), let old = package.added.first(where: { $0.id == id }),
              let document = old.origin.flatMap(environment.findDesign) else { return }
        commitTweakNow()
        state.addProblem = nil
        state.adding = old.name
        work.add { [self] ticket in await take(from: document, named: old.name, inPlaceOf: old, ticket) }
    }

    /// Looks whether the documents the added designs came from have changed since. Nothing is taken
    /// from them: the user is told, and chooses.
    public func lookForChangedOriginals() {
        let changed = Set(package.added.filter { design in
            guard let document = design.origin.flatMap(environment.findDesign) else { return false }
            return Self.fingerprint(ofDocument: document).map { $0 != design.madeFrom } ?? false
        }.map(\.id))
        if state.changedOriginals != changed { state.changedOriginals = changed }
    }

    // MARK: the list

    /// Each change to the list is saved at once, as its own undo step, and sliced once it has been
    /// still for a moment: a count is stepped several times on the way to a number.
    private func change(to designs: [AddedDesign], as actionName: String) {
        let before = package.added
        commitTweakNow()
        putBack(added: designs)
        recordChoice(actionName, from: before, to: designs) { [weak self] in self?.putBack(added: $0) }
    }

    private func putBack(added designs: [AddedDesign]) {
        guard package.added != designs else { return }
        package.setAdded(designs)
        showAdded()
        endPreview()
        showProjectPrint()
        outdateSlice()
        // At once: the file that was sliced is of another bed, and must not be offered meanwhile.
        sliced = nil
        tellAgentPrintedWith()
        work.add { [self] _ in
            await prepare()
            await stopSlicing()
            sliced = nil
            sliceError = nil
            guard package.head != nil else { return rest() }
            if let current { await placeCopies(ofSize: current.size) }
            showFigures()
            rest()
        }
        sliceWhenStill()
    }

    /// Brings the state in line with what the document keeps of the added designs.
    func showAdded() {
        let designs = package.added
        if state.added != designs {
            state.added = designs
            // Where they stood is for another list.
            state.addedPlacement = nil
            if designs.isEmpty { state.bedProblem = nil }
        }
        var meshes = state.addedMeshes.filter { id, _ in designs.contains { $0.id == id } }
        for design in designs where meshes[design.id] == nil {
            meshes[design.id] = package.files(ofAdded: design.id)[AddedDesign.Kept.mesh].flatMap { try? ViewportMesh(data: $0) }
        }
        if state.addedMeshes != meshes { state.addedMeshes = meshes }
        let terms = Dictionary(uniqueKeysWithValues: designs.compactMap { design in design.source.map { (design.id, LicenceRules.terms(for: $0.licence)) } })
        if state.addedTerms != terms { state.addedTerms = terms }
        lookForChangedOriginals()
    }

    private func tellAgentPrintedWith() {
        record.notesForAgent.removeAll { $0.hasPrefix(AgentText.printedWithPrefix) }
        tellAgent(AgentText.printedWith(package.added))
    }

    /// The added designs as a print file of them is remembered, each by the copy that was taken of it.
    var printedOthers: [PrintedOther]? {
        package.added.isEmpty ? nil : package.added.map { PrintedOther(name: $0.name, copies: $0.count, id: $0.id) }
    }

    /// Writes what is kept of the added designs where only the app writes, for the slicer to read.
    func slicedWith() throws -> [SlicedWith] {
        let designs = package.added
        return try folder.keep(added: designs.map { ($0.id, package.files(ofAdded: $0.id)) }).enumerated().map {
            SlicedWith(folder: $0.element, copies: designs[$0.offset].count)
        }
    }

    // MARK: taking a design

    private struct NotAdded: Error { var reason: String }

    /// What the toolkit reads of an added design: `piece.json`.
    private struct Piece: Encodable {
        struct Body: Encodable { var label: String; var colour: String?; var filament: String }
        var name: String
        var filament: String
        var colour: String?
        var bodies: [Body]
    }

    private static func name(of document: URL) -> String {
        let name = document.deletingPathExtension().lastPathComponent
        return name.isEmpty ? "Design" : name
    }

    /// Runs inside a job. The design is built here, from its own code, because a print needs the
    /// whole of each body and a document keeps only what it shows.
    private func take(from document: URL, named name: String, inPlaceOf old: AddedDesign?, _ ticket: SerialWork.Ticket) async {
        defer {
            state.adding = nil
            rest()
        }
        await prepare()
        state.activity = Activity(.building, old == nil ? "Adding “\(name)” to the print…" : "Updating “\(name)”…")
        do {
            var design = try await copy(of: document, named: name)
            guard ticket.isCurrent, !isClosed else { return }
            var designs = package.added
            if let old {
                // Taken off the print meanwhile, it stays off.
                guard let index = designs.firstIndex(of: old) else { return }
                design.count = old.count
                designs[index] = design
            } else {
                designs.append(design)
            }
            change(to: designs, as: old == nil ? "Add to Print" : "Update Added Design")
        } catch let refusal as NotAdded {
            state.addProblem = refusal.reason
        } catch {
            if !(error is CancellationError) { state.addProblem = "“\(name)” could not be added: \(Words.shortened(error.localizedDescription))" }
        }
    }

    /// Reads another design's document, builds it for this design's printer in a folder of its own,
    /// and keeps what the print needs. The other document is only read.
    private func copy(of document: URL, named name: String) async throws -> AddedDesign {
        if let print = state.projectPrint, print.choice != .apps {
            throw NotAdded(reason: "This design is printed as its designer set it up, and those settings are for the designer’s plate by itself. To print another design with it, choose 3-DPO’s settings first.")
        }
        let other: DesignPackage, otherRecord: SessionRecord?
        do {
            let wrapper = try FileWrapper(url: document, options: .immediate)
            other = try DesignPackage(fileWrapper: wrapper)
            otherRecord = wrapper.child(PackageLayout.session)?.fileContents.flatMap { try? JSONDecoder().decode(SessionRecord.self, from: $0) }
        } catch {
            throw NotAdded(reason: "“\(name)” could not be opened: \(error.localizedDescription)")
        }
        if otherRecord?.workingFolder == record.workingFolder, other.code == package.code {
            throw NotAdded(reason: "This is the design you are adding to. To print more of it, use Copies.")
        }
        guard other.head != nil else {
            throw NotAdded(reason: "“\(name)” has no object yet, so there is nothing of it to print.")
        }
        if other.split != nil {
            throw NotAdded(reason: "“\(name)” is split into pieces, and those are printed from its own window.")
        }
        if Self.isPrintedAsDesigned(other, otherRecord) {
            throw NotAdded(reason: "“\(name)” is printed as its designer set it up, and those settings cannot be used for a bed shared with other designs. Open it, choose 3-DPO’s settings under Print, save it, and add it again.")
        }

        // For this design's printer, in the other design's own filaments and colours.
        let theirs = other.printerSettings ?? environment.template.printerSettings
        var settings = theirs
        if var mixed = printer, let chosen = PrinterSettings(toml: theirs) {
            mixed.filament = chosen.filament
            mixed.colour = chosen.colour
            mixed.bodies = chosen.bodies
            settings = mixed.written(into: printerSettings())
        }
        let location = DesignLocation(workingFolder: addedFolder, name: "added")
        try? FileManager.default.removeItem(at: addedFolder)
        defer { try? FileManager.default.removeItem(at: addedFolder) }
        let sources = Dictionary(uniqueKeysWithValues: other.sourceFileNames.compactMap { file in
            other.sourceFile(file).map { (ImportedFiles.path(of: file), $0) }
        })
        try WorkingFolder(design: location).prepare(code: other.code, printerSettings: settings, instructions: "", guides: [:], sources: sources)
        let builder = environment.makeEngine(location)
        let result: FullBuild
        do {
            result = try await builder.fullBuild(BuildOptions())
        } catch {
            await builder.shutdown()
            throw error
        }
        await builder.shutdown()
        guard case .built(let report) = result else {
            throw NotAdded(reason: "“\(name)” does not build as it is saved, so it cannot be printed. Open it and fix it first.")
        }
        if let failed = report.checks.first(where: { $0.status == .fail }) {
            throw NotAdded(reason: "“\(name)” cannot be printed on this printer as it is: \(state.units.text(fromToolkit: failed.detail)).")
        }

        var files = [AddedDesign.Kept.mesh: report.mesh.data]
        let usual = report.filaments.first?.name ?? PrinterSettings(toml: settings)?.filament ?? ""
        var piece = Piece(name: name, filament: usual, colour: report.bodies.isEmpty ? report.filaments.first?.colour : nil, bodies: [])
        do {
            if report.bodies.isEmpty {
                files[AddedDesign.Kept.stl] = try Data(contentsOf: report.stl)
            }
            for (index, body) in report.bodies.enumerated() {
                files[AddedDesign.Kept.body(index + 1)] = try Data(contentsOf: location.outputFolder.appending(path: AddedDesign.Kept.bodyPath(index + 1)))
                piece.bodies.append(Piece.Body(label: body.label, colour: body.colour, filament: report.filaments.first { $0.slot == body.slot }?.name ?? usual))
            }
            files[AddedDesign.Kept.piece] = try JSONEncoder().encode(piece)
        } catch {
            throw NotAdded(reason: "“\(name)” was built, but what it is printed from could not be read: \(error.localizedDescription)")
        }
        let design = AddedDesign(
            name: name, size: report.size, filaments: report.filaments, bodies: report.bodies, source: other.sourceAttribution?.credit,
            origin: otherRecord?.workingFolder, madeFrom: Self.fingerprint(code: other.code, printerSettings: theirs))
        package.keep(files, ofAdded: design.id)
        return design
    }

    /// Where an added design is built: beside the working folder, and gone again once it is.
    private var addedFolder: URL {
        folder.url.deletingLastPathComponent().appending(component: folder.url.lastPathComponent + "-added")
    }

    /// Whether a saved design is an imported project that is sliced with its designer's settings,
    /// as `Session+Files` decides it for the design that is open.
    private static func isPrintedAsDesigned(_ package: DesignPackage, _ record: SessionRecord?) -> Bool {
        guard let project = package.sourceAttribution?.project, package.sourceFileNames.contains(ImportedFiles.project),
              let head = package.head.flatMap(package.iteration),
              package.history.contains(where: { $0.kind == .imported && $0.codeHash == head.codeHash }) else { return false }
        if (record?.copies ?? 1) > 1 { return false }
        return (record?.projectSettings ?? (project.layerCommands == 0 ? .designers : nil)) != .apps
    }

    // MARK: whether the original has changed

    /// Stands for what an added design is made from: the code, and what it is printed in. Its
    /// printer and its print quality are not part of it, since they are not taken.
    private static func fingerprint(code: String, printerSettings: String) -> String {
        let chosen = PrinterSettings(toml: printerSettings)
        let bodies = (chosen?.bodies ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.colour ?? "")/\($0.value.filament ?? "")" }
        let printedIn = chosen.map { ([$0.filament, $0.colour ?? ""] + bodies).joined(separator: "\n") } ?? printerSettings
        return WorkingFolder.hash(code + "\n\u{0}\n" + printedIn)
    }

    /// The same of a document on disk, read without opening it. `nil` if it cannot be read.
    private static func fingerprint(ofDocument document: URL) -> String? {
        guard let code = try? String(contentsOf: document.appending(path: PackageLayout.code), encoding: .utf8) else { return nil }
        let settings = try? String(contentsOf: document.appending(path: PackageLayout.printer), encoding: .utf8)
        return settings.map { fingerprint(code: code, printerSettings: $0) }
    }
}
