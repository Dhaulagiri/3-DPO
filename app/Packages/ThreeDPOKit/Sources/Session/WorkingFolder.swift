import Core
import CryptoKit
import Foundation

/// The folder a design is worked on in. It belongs to the agent and the engine and is outside
/// the document: nothing but the document writes into an open package, so a turn happens here and
/// its result is brought into the document when the turn ends.
///
/// Everything in it can be made again from the document, so it may be deleted while the
/// document is closed.
struct WorkingFolder: Sendable {
    let design: DesignLocation

    var url: URL { design.workingFolder }

    /// Both agents find their instructions under their own file name.
    static let instructionFiles = ["AGENTS.md", "CLAUDE.md"]
    static let attachmentsFolder = "attachments"
    static let pinPicturesFolder = "pins"

    /// Makes the folder, or brings one that is already there into line with the document.
    /// - Parameter guides: What an agent reads when it needs to, by file name. The instructions name them.
    func prepare(code: String, printerSettings: String, instructions: String, guides: [String: String], sources: [String: Data]) throws {
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)
        try write(printerSettings: printerSettings)
        try write(instructions: instructions)
        for (name, text) in guides { try write(Data(text.utf8), to: url.appending(component: name)) }
        for (name, data) in sources { try write(data, to: design.folder.appending(component: name)) }
        try write(code: code)
    }

    func write(instructions: String) throws {
        for name in Self.instructionFiles { try write(Data(instructions.utf8), to: url.appending(component: name)) }
    }

    func write(printerSettings: String) throws {
        try write(Data(printerSettings.utf8), to: url.appending(component: PackageLayout.printer))
    }

    func write(code: String) throws {
        try write(Data(code.utf8), to: design.script)
    }

    /// The design's code as it is now. `nil` if the file is gone or is not text.
    func code() -> String? {
        try? String(contentsOf: design.script, encoding: .utf8)
    }

    /// Copies files the user attached to where the agent can read them. A picture in a form it
    /// could not read is copied in one that it can. A drawing's own outlines are exact, so it is
    /// there as well, for the trace, under the name its picture has.
    func attach(_ files: [URL]) -> [AttachedFile] {
        let folder = url.appending(component: Self.attachmentsFolder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return files.compactMap { file in
            let picture = ReadablePicture(copyOf: file)
            let base = file.deletingPathExtension().lastPathComponent
            let isDrawing = AttachedFile.isDrawing(file)
            let ending = picture?.fileExtension ?? file.pathExtension
            let endings = isDrawing && picture != nil ? [ending, file.pathExtension] : [ending]
            var stem = base
            var copy = 1
            func name(_ ending: String) -> String { ending.isEmpty ? stem : "\(stem).\(ending)" }
            while endings.contains(where: { FileManager.default.fileExists(atPath: folder.appending(component: name($0)).path) }) {
                copy += 1
                stem = "\(base) \(copy)"
            }
            func path(_ ending: String) -> String { "./\(Self.attachmentsFolder)/\(name(ending))" }
            do {
                if let picture { try picture.data.write(to: folder.appending(component: name(ending))) }
                if picture == nil || isDrawing {
                    try FileManager.default.copyItem(at: file, to: folder.appending(component: name(file.pathExtension)))
                }
                return AttachedFile(path: path(ending), drawing: isDrawing ? path(file.pathExtension) : nil)
            } catch {
                return nil
            }
        }
    }

    /// Puts the picture of a request's pins where the agent can open it, and returns its path
    /// relative to the folder. Each has a name of its own, because the conversation still names
    /// the earlier ones.
    func write(pinPicture: Data) throws -> String {
        let folder = url.appending(component: Self.pinPicturesFolder)
        var number = 1
        while FileManager.default.fileExists(atPath: folder.appending(component: "request-\(number).png").path) { number += 1 }
        try write(pinPicture, to: folder.appending(component: "request-\(number).png"))
        return "./\(Self.pinPicturesFolder)/request-\(number).png"
    }

    /// Where the app keeps the sliced file: beside the working folder, not in it. The slicer
    /// leaves the file in the design's folder, where the design's own code and the agent can
    /// write, so what may later go to the printer is a copy made the moment the slice ends, in a
    /// folder that only the app writes.
    var printFolder: URL {
        url.deletingLastPathComponent().appending(component: url.lastPathComponent + "-print")
    }

    /// Copies a file the slicer has just written to `printFolder` and returns the copy.
    func keep(printFile: URL) throws -> URL {
        // Read and written as bytes, so that what is kept is a plain file whatever was there.
        let data = try Data(contentsOf: printFile)
        try FileManager.default.createDirectory(at: printFolder, withIntermediateDirectories: true)
        let kept = printFolder.appending(component: printFile.lastPathComponent)
        try data.write(to: kept, options: .atomic)
        return kept
    }

    /// Whether a place, with every link in it followed, is in a folder. Agents and designs write in
    /// theirs, and could leave a link there that leads out of it.
    static func isInside(_ place: URL, _ folder: URL) -> Bool {
        guard let place = realpath(place.path, nil) else { return false }
        defer { free(place) }
        guard let folder = realpath(folder.path, nil) else { return false }
        defer { free(folder) }
        return String(cString: place).hasPrefix(String(cString: folder) + "/")
    }

    /// The contents of a plain file in a folder. `nil` for a link, anything outside, and one that is too big.
    static func plainFile(_ file: URL, in folder: URL, upTo largest: Int) -> Data? {
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink == false, (values?.fileSize ?? .max) <= largest, isInside(file, folder) else { return nil }
        return try? Data(contentsOf: file)
    }

    /// Puts an imported project where only the app writes, for the slicer to read.
    func keep(project: Data) throws -> URL {
        let file = printFolder.appending(component: "project.3mf")
        try write(project, to: file)
        return file
    }

    /// Puts what the document keeps of the designs printed with this one where only the app writes,
    /// each in a folder of its own as the toolkit reads it, and returns those folders in order.
    func keep(added: [(id: UUID, files: [String: Data])]) throws -> [URL] {
        let all = printFolder.appending(component: "with")
        let wanted = Set(added.map(\.id.uuidString))
        for name in (try? FileManager.default.contentsOfDirectory(atPath: all.path)) ?? [] where !wanted.contains(name) {
            try? FileManager.default.removeItem(at: all.appending(component: name))
        }
        return try added.map { id, files in
            let target = all.appending(component: id.uuidString)
            for (name, data) in files where name != AddedDesign.Kept.mesh {
                let body = name.wholeMatch(of: /body-(\d+)\.stl/).flatMap { Int($0.1) }
                try write(data, to: target.appending(path: body.map(AddedDesign.Kept.bodyPath) ?? name))
            }
            return target
        }
    }

    /// A file that already says the same is left alone, so that its date does not change.
    private func write(_ data: Data, to file: URL) throws {
        if (try? Data(contentsOf: file)) == data { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    /// Says whether the exported files that the slicer reads are the ones a build wrote: the part,
    /// and each body of a part in several colours.
    func exportedHash() -> String {
        let bodies = design.outputFolder.appending(component: "bodies")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: bodies.path)) ?? []).sorted()
        let files = [design.outputFolder.appending(component: PackageLayout.Cached.stl)] + names.map { bodies.appending(component: $0) }
        var all = SHA256()
        for file in files {
            all.update(data: Data(SHA256.hash(data: Data(file.lastPathComponent.utf8))))
            all.update(data: Data(SHA256.hash(data: (try? Data(contentsOf: file)) ?? Data())))
        }
        return all.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The same for the pieces of a split object, which the slicer reads too.
    func piecesHash() -> String {
        let folder = design.outputFolder.appending(component: "split")
        let files = ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).sorted()
        var all = SHA256()
        // The slicer writes each bed's print file here, and what the 3D view draws is not read again.
        for file in files where !file.hasPrefix("bed-") && !file.hasSuffix(".\(ViewportMesh.fileExtension)") {
            all.update(data: Data(SHA256.hash(data: Data(file.utf8))))
            all.update(data: Data(SHA256.hash(data: (try? Data(contentsOf: folder.appending(path: file))) ?? Data())))
        }
        return all.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The same hash the document files an iteration's code under.
    static func hash(_ code: String) -> String {
        SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
