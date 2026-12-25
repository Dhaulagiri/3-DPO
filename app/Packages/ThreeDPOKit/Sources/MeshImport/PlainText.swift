import Foundation

/// A description as words only. Descriptions are written in HTML with pictures from MakerWorld's
/// servers; showing one as it is would load them. Nothing here is fetched, run or opened: what
/// comes out is text for a view to draw letter by letter.
///
/// The worker has already done this once. It is done again here because the worker's reply is
/// about an untrusted file.
public enum PlainText {
    public static let limit = 20_000

    public static func from(_ markup: String) -> String {
        var text = String(markup.prefix(limit * 5))
        // What is inside these is not for reading. One that never ends takes the rest with it.
        for element in ["script", "style"] {
            text = text.replacing(try! Regex("(?is)<\(element)\\b.*?(?:</\(element)\\s*>|\\z)"), with: " ")
        }
        text = text.replacing(/(?s)<!--.*?(?:-->|\z)/, with: "")
        text = text.replacing(/(?i)<\/?(?:p|br|div|li|tr|h[1-6]|figure|blockquote)\b[^<>]*>/, with: "\n")
        // A tag starts with a letter, so "walls < 2 mm" is left as it is.
        text = text.replacing(/<[\/!?]?[A-Za-z][^>]*(?:>|\z)/, with: "")
        text = withoutEntities(text)
        text = text.replacing(/(?i)\b[a-z][a-z0-9+.-]*:\/\/[^\s"'<>]+/) { address(String($0.output)) }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { printable(String($0)).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return String(lines.filter { !$0.isEmpty }.joined(separator: "\n").prefix(limit))
    }

    /// Without control characters, and without the invisible ones that turn the direction of the
    /// text around them and so can make a line read as something else.
    static func printable(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: " "
            default: scalar
            }
        }))
    }

    /// An address in the text stays as words, without the part that signs a download link. One on
    /// MakerWorld's file server is a picture or a download, and goes.
    private static func address(_ text: String) -> String {
        guard ["http", "https"].contains(text.prefix { $0 != ":" }.lowercased()) else { return "" }
        let kept = text.prefix { $0 != "?" }
        return kept.lowercased().contains("bblmw.com") ? "" : String(kept)
    }

    private static let entities = ["lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "amp": "&"]

    /// Each is replaced once, so that what `&amp;lt;` becomes is not read again.
    private static func withoutEntities(_ text: String) -> String {
        text.replacing(/&(?:#(\d{1,7})|#[xX]([0-9A-Fa-f]{1,6})|([A-Za-z]+));/) { match in
            let number = match.1.flatMap { UInt32($0) } ?? match.2.flatMap { UInt32($0, radix: 16) }
            if let number { return Unicode.Scalar(number).map { String(Character($0)) } ?? "" }
            return match.3.flatMap { entities[$0.lowercased()] } ?? String(match.output.0)
        }
    }
}
