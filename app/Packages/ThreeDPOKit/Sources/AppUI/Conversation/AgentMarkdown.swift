import Foundation

/// An agent's message, which it writes in Markdown, taken apart into what is drawn one under
/// the other: paragraphs, headings, list items, code.
struct AgentMarkdown: Equatable {
    struct Block: Equatable, Identifiable {
        enum Kind: Equatable {
            case paragraph
            case heading(Int)
            case code
            case rule
            /// One row of a table, its cells in `cells`.
            case row(isHeader: Bool)
        }

        /// Its place in the message, which stays the same while more text arrives after it.
        var id: Int
        var kind: Kind
        var text: AttributedString
        var cells: [AttributedString] = []
        /// What stands before the first block of a list item: "•", "2.".
        var marker: String?
        /// How many lists it is inside.
        var depth = 0
        var isQuoted = false
    }

    var blocks: [Block]

    /// - Parameter isArriving: The message is still being written, so its end is half a word of
    ///   Markdown. See `settled`.
    init(_ text: String, isArriving: Bool = false) {
        let source = isArriving ? Self.settled(text) : text
        guard let parsed = try? AttributedString(markdown: source, options: .init(interpretedSyntax: .full)) else {
            blocks = [Block(id: 0, kind: .paragraph, text: AttributedString(text))]
            return
        }
        blocks = []
        var last: (intent: PresentationIntent?, row: Int?) = (nil, nil)
        var markedItems: Set<Int> = []
        for run in parsed.runs {
            let components = run.presentationIntent?.components ?? []
            var piece = AttributedString(parsed[run.range])
            piece.presentationIntent = nil
            // Nothing is fetched for a picture; its description is shown in its place.
            piece.imageURL = nil
            // A link opens only when it is clicked, and then only a web page: one that starts
            // another app, such as Bambu Connect, is not the agent's to offer.
            if let link = piece.link, !["https", "http"].contains(link.scheme?.lowercased() ?? "") { piece.link = nil }

            let row = components.first { if case .tableRow = $0.kind { true } else if case .tableHeaderRow = $0.kind { true } else { false } }
            if let row {
                let isSameCell = !blocks.isEmpty && last.intent == run.presentationIntent
                if row.identity != last.row {
                    let isHeader = if case .tableHeaderRow = row.kind { true } else { false }
                    blocks.append(Block(id: blocks.count, kind: .row(isHeader: isHeader), text: AttributedString()))
                }
                if isSameCell, let end = blocks[blocks.count - 1].cells.indices.last {
                    blocks[blocks.count - 1].cells[end] += piece
                } else {
                    blocks[blocks.count - 1].cells.append(piece)
                }
                last = (run.presentationIntent, row.identity)
                continue
            }
            if !blocks.isEmpty, last.intent == run.presentationIntent {
                blocks[blocks.count - 1].text += piece
                continue
            }
            var block = Block(id: blocks.count, kind: .paragraph, text: piece)
            var item: Int?
            // From the inside out: the first list item is the one this block belongs to.
            for (index, component) in components.enumerated() {
                switch component.kind {
                case .header(let level): block.kind = .heading(level)
                case .codeBlock: block.kind = .code
                case .thematicBreak: block.kind = .rule
                case .blockQuote: block.isQuoted = true
                case .orderedList, .unorderedList: block.depth += 1
                case .listItem(let ordinal) where item == nil:
                    item = component.identity
                    guard markedItems.insert(component.identity).inserted else { continue }
                    let isOrdered = components.dropFirst(index + 1).first.map { $0.kind == .orderedList } ?? false
                    block.marker = isOrdered ? "\(ordinal)." : "•"
                default: break
                }
            }
            if block.kind == .code { block.text = Self.withoutLastBreak(block.text) }
            blocks.append(block)
            last = (run.presentationIntent, nil)
        }
    }

    private static func withoutLastBreak(_ text: AttributedString) -> AttributedString {
        var text = text
        if text.characters.last == "\n" { text.characters.removeLast() }
        return text
    }

    // MARK: while the text arrives

    /// The text as it will read once the piece of Markdown at its end is finished, so that nothing
    /// is drawn one way and a moment later another. A line that so far holds only a marker waits
    /// for its words: under a paragraph a lone "-" would turn the paragraph into a heading. Bold,
    /// italic and code that have been opened are closed.
    static func settled(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let isFence = { (line: String) in line.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
        if lines.count(where: isFence).isMultiple(of: 2) == false {
            // Inside a code block, only the closing fence is still to come.
            if let last = lines.last, last.wholeMatch(of: /\s*`{1,2}/) != nil { lines.removeLast() }
            return lines.joined(separator: "\n")
        }
        guard var line = lines.popLast() else { return text }
        if line.wholeMatch(of: /\s*([-*+=#>`~_]+|\d{1,3}[.)]?)?\s*/) != nil {
            return lines.joined(separator: "\n")
        }
        // A link is its words until its address is complete.
        line.replace(/(^|[\s(])!?\[([^\[\]]*)\](\([^()]*)?$/) { "\($0.output.1)\($0.output.2)" }
        line.replace(/(^|\s)!?\[([^\[\]]*)$/) { "\($0.output.1)\($0.output.2)" }
        return (lines + [closed(line)]).joined(separator: "\n")
    }

    /// Closes what one line has opened and not closed.
    private static func closed(_ line: String) -> String {
        var characters = Array(line)
        // An opener with nothing after it yet.
        while let last = characters.last, "*`".contains(last), isOpener(at: characters.count - 1, in: characters) { characters.removeLast() }
        var open: [String] = []
        var index = 0
        while index < characters.count {
            var length = 1
            let character = characters[index]
            if character == "`" || character == "*" {
                while index + length < characters.count, characters[index + length] == character { length += 1 }
                let mark = String(repeating: character, count: length)
                let isInCode = open.last?.first == "`"
                if open.last == mark {
                    open.removeLast()
                } else if index + length == characters.count, open.last?.first == character {
                    // The first half of the closing mark.
                    characters.removeLast(length)
                } else if !isInCode, length <= 3 {
                    let next = index + length < characters.count ? characters[index + length] : " "
                    if character == "`" || !next.isWhitespace { open.append(mark) }
                }
            }
            index += length
        }
        var end = String(characters)
        if !open.isEmpty {
            // Space inside the closing mark would stop it closing.
            while end.last?.isWhitespace == true { end.removeLast() }
        }
        return end + open.reversed().joined()
    }

    /// Whether the mark at the very end begins something: there is space before the run of marks.
    private static func isOpener(at index: Int, in characters: [Character]) -> Bool {
        var start = index
        while start > 0, "*`".contains(characters[start - 1]) { start -= 1 }
        return start == 0 || characters[start - 1].isWhitespace || "([“\"".contains(characters[start - 1])
    }
}
