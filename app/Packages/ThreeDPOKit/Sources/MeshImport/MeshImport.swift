// What the app makes of an imported model file: who to credit, what its licence allows, and its
// description as plain text. The file itself is read only by the engine's sandboxed worker, and
// everything here works on the worker's report.

import Core
import Foundation

public enum ModelSource {
    /// The attribution to keep for a file the worker has read. There always is one: a file that
    /// says nothing about itself, as an STL does, still came from somewhere, and the user is told
    /// that nothing is known about it.
    public static func attribution(for imported: MeshImport) -> SourceAttribution {
        var source = imported.attribution ?? SourceAttribution()
        source.title = line(source.title)
        source.designer = line(source.designer)
        source.profileAuthor = line(source.profileAuthor)
        source.licence = line(source.licence)
        // A file does not carry a link to its page, and one that claims to is not believed.
        source.pageLink = nil
        source.descriptionText = imported.descriptionText.map(PlainText.from).flatMap { $0.isEmpty ? nil : $0 }
        source.project = imported.project
        return source
    }

    /// One line of the file's own words, or `nil` if there is nothing in it to read.
    private static func line(_ text: String?) -> String? {
        guard let text else { return nil }
        let words = PlainText.printable(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : String(words.prefix(300))
    }
}
