import Foundation
import Testing

/// Rules for reading files the app does not control: a shared document, and whatever the design
/// worker writes, which runs the design's own code.
@Suite struct FileReadingRules {
    private static func lines() throws -> [(place: String, text: String)] {
        let files = FileManager.default.enumerator(at: ImportTable.sources, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        return try files.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
                .filter { !$0.element.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .map { ("\(file.deletingLastPathComponent().lastPathComponent)/\(file.lastPathComponent):\($0.offset + 1)", $0.element) }
        }
    }

    /// A mapped file stays the file: whoever can write it can change or cut short what the app has
    /// already checked, and a cut-short mapping ends the app. Read a copy, `Data(contentsOf:)`.
    @Test func noFileIsMapped() throws {
        let mapped = /\.mappedIfSafe|\.alwaysMapped|\.mappedRead|mmap\(/
        #expect(try Self.lines().filter { $0.text.contains(mapped) }.map(\.place) == [])
    }

    /// `FileWrapper` raises an Objective-C exception, which nothing can catch, when a folder is
    /// asked for its contents or a file for its children. Use `fileContents`, `children` and
    /// `child(_:)` from DesignPackage+Files.swift, which ask what the wrapper is first. That file
    /// alone may touch the raw properties.
    @Test func aWrapperIsAskedWhatItIsFirst() throws {
        let raw = /\.regularFileContents\b|\.fileWrappers\b/
        let helpers = "DesignDocument/DesignPackage+Files.swift:"
        #expect(try Self.lines().filter { $0.text.contains(raw) && !$0.place.hasPrefix(helpers) }.map(\.place) == [])
    }
}
