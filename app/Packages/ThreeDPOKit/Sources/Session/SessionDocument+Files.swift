import Core
import DesignDocument
import Foundation

extension SessionDocument: DesignFiles {
    /// The design's name as a file's: without the document's extension, which the system shows in
    /// `displayName` for people who have asked to see extensions.
    public var fileName: String {
        let name = fileURL?.deletingPathExtension().lastPathComponent ?? displayName ?? ""
        let plain = name.replacing(/[\/:]/, with: "-").drop { $0 == "." || $0.isWhitespace }.prefix(80)
        return plain.isEmpty ? "Design" : String(plain)
    }

    public func makeFile(_ file: DesignFile) throws -> URL {
        try makeFile(named: "\(fileName).\(file.fileExtension)") { try write(file, to: $0) }
    }

    public func makePrintFile(ofBed bed: Int) throws -> URL {
        guard let ready = session.state.bedPrints.first(where: { $0.bed == bed }) else { throw NoSuchFile(what: "Bed \(bed) has no print file yet. It is made once the bed has been sliced.") }
        return try makeFile(named: "\(fileName) bed \(bed).\(DesignFile.printFile.fileExtension)") { try Data(contentsOf: ready.file.file).write(to: $0) }
    }

    private func makeFile(named name: String, _ write: (URL) throws -> Void) throws -> URL {
        // The system clears its temporary folder. The app does not, because it cannot know when
        // whoever was given the file has finished reading it.
        let folder = FileManager.default.temporaryDirectory.appending(component: "3dpo-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(component: name)
        do {
            try write(url)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return url
    }

    private func write(_ file: DesignFile, to url: URL) throws {
        switch file {
        case .design:
            // A copy: the document stays where it is, and as edited as it was.
            try fileWrapper(ofType: DocumentType.typeIdentifier).write(to: url, options: .atomic, originalContentsURL: fileURL)
        case .designWithoutHistory: try exportWithoutHistory(to: url)
        case .model, .cadModel:
            // From the document and not from the working folder, where an agent can write.
            guard let data = session.package.modelFile(file) else {
                throw NoSuchFile(what: "The part has no such file yet. Wait until it has been built, then try again.")
            }
            try data.write(to: url)
        case .printFile:
            guard let ready = session.state.printFile else { throw NoSuchFile(what: "The part has no print file yet. It is made once the part has been sliced.") }
            try Data(contentsOf: ready.file).write(to: url)
        }
    }

    struct NoSuchFile: LocalizedError {
        var what: String
        var errorDescription: String? { what }
    }
}
