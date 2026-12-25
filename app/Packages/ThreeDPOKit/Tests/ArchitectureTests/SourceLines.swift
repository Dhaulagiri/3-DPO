import Foundation
import Testing

/// Every line of a module's sources, and where it is, for the rules that read them.
enum SourceLines {
    static func of(_ module: String) throws -> [(place: String, text: String)] {
        let folder = ImportTable.sources.appending(component: module)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        return try files.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
                .map { ("\(file.lastPathComponent):\($0.offset + 1)", $0.element) }
        }
    }
}
