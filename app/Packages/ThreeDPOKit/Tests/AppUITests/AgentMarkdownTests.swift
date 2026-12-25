@testable import AppUI
import Foundation
import Testing

/// What an agent writes, taken apart for the conversation.
@Suite struct AgentMarkdownTests {
    /// Each block in a line: its depth, marker and words.
    private func outline(_ text: String, isArriving: Bool = false) -> [String] {
        AgentMarkdown(text, isArriving: isArriving).blocks.map { block in
            let words = block.cells.isEmpty ? String(block.text.characters) : block.cells.map { String($0.characters) }.joined(separator: " | ")
            let kind = switch block.kind {
            case .paragraph: ""
            case .heading(let level): "h\(level) "
            case .code: "code "
            case .rule: "rule"
            case .row(let isHeader): isHeader ? "header " : "row "
            }
            return String(repeating: ">", count: block.depth) + (block.marker ?? "") + kind + (block.kind == .rule ? "" : words)
        }
    }

    private func bold(_ text: String, isArriving: Bool = false) -> [String] {
        AgentMarkdown(text, isArriving: isArriving).blocks.flatMap { block in
            block.text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }.map { String(block.text[$0.range].characters) }
        }
    }

    @Test func listsHeadingsAndCodeBecomeBlocks() {
        #expect(outline("""
            I built the block.

            - **Hole size:** 6.2 mm
            - Print:
              1. flat
              2. no supports

              On the bed.
            - `WALL` is a control

            ## Next
            ```python
            WALL = 2

            HEIGHT = 3
            ```
            ---
            Done.
            """) == [
            "I built the block.", ">•Hole size: 6.2 mm", ">•Print:", ">>1.flat", ">>2.no supports", ">On the bed.", ">•WALL is a control",
            "h2 Next", "code WALL = 2\n\nHEIGHT = 3", "rule", "Done.",
        ])
        #expect(bold("- **Hole size:** 6.2 mm") == ["Hole size:"])
    }

    @Test func tablesKeepTheirCells() {
        #expect(outline("| Name | Size |\n|---|---|\n| **Wall** x | 2 mm |") == ["header Name | Size", "row Wall x | 2 mm"])
    }

    /// Words must not vanish because they look like something else.
    @Test func nothingWrittenIsLost() {
        #expect(outline("Use <LENGTH> and 3 * 4 * 5, a_b_c.").joined().contains("<LENGTH> and 3 * 4 * 5, a_b_c."))
        #expect(outline("<div>\nhello\n</div>").joined().contains("hello"))
        #expect(outline("one  \ntwo") == ["one\ntwo"])
    }

    @Test func onlyWebLinksCanBeClickedAndPicturesAreWords() {
        func links(_ text: String) -> [String] {
            AgentMarkdown(text).blocks.flatMap { $0.text.runs.compactMap { $0.link?.absoluteString } }
        }
        #expect(links("[docs](https://example.com/a)") == ["https://example.com/a"])
        for address in ["bambu-connect://import-file?path=x", "file:///etc/hosts", "relative/path"] {
            #expect(links("[docs](\(address))").isEmpty, "\(address)")
        }
        let picture = AgentMarkdown("![a sketch](https://example.com/a.png)").blocks
        #expect(picture.first.map { String($0.text.characters) } == "a sketch")
        #expect(picture.allSatisfy { $0.text.runs.allSatisfy { $0.imageURL == nil && $0.link == nil } })
    }

    @Test func halfWrittenMarkdownIsDrawnAsItWillBe() {
        #expect(bold("- **Hole si", isArriving: true) == ["Hole si"])
        #expect(outline("Words\n-", isArriving: true) == ["Words"])
        #expect(outline("Words\n\n- one\n- **", isArriving: true) == ["Words", ">•one"])
        #expect(outline("See [the do", isArriving: true) == ["See the do"])
        #expect(outline("See [the docs](https://exa", isArriving: true) == ["See the docs"])
        #expect(outline("Set `WAL", isArriving: true) == ["Set WAL"])
        #expect(outline("```\nWALL = 2\n``", isArriving: true) == ["code WALL = 2"])
        #expect(outline("3 * 4", isArriving: true) == ["3 * 4"])
    }

    /// Letter by letter, what has been drawn stays and only grows: no mark shows and then goes,
    /// and no paragraph turns into a heading or a list on the way.
    @Test func arrivingTextOnlyGrows() {
        let text = """
            I built it at **40 × 20 mm**, with a *clear* hole.

            - **Hole size:** set `HOLE_COMPENSATION` to 0.
            - Second, with **bold** in it
              1. nested

            ```python
            WALL = 2
            ```

            See [the docs](https://example.com). Done.
            """
        var before: [String] = []
        for end in text.indices.dropFirst() {
            let now = outline(String(text[..<end]), isArriving: true)
            #expect(now.count >= before.count, "\(text[..<end])")
            for (old, new) in zip(before, now) {
                #expect(new.hasPrefix(old.trimmingCharacters(in: .whitespaces)), "“\(old)” became “\(new)”")
            }
            before = now
        }
        #expect(outline(text) == outline(text, isArriving: true))
    }
}
