import Foundation
import Testing

/// Rules for the views that hold for every line of them, and are easy to break by accident.
@Suite struct AccessibilityRules {
    private static func lines(of module: String) throws -> [(place: String, text: String)] {
        let folder = ImportTable.sources.appending(component: module)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)
        return try files.flatMap { file in
            try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").enumerated()
                .map { ("\(file.lastPathComponent):\($0.offset + 1)", $0.element) }
        }
    }

    /// The app moves nothing of its own accord, so there is nothing for Reduce Motion to turn off.
    /// Whoever adds an animation has to ask for `accessibilityReduceMotion` and say so here.
    @Test(arguments: ["AppUI", "Viewport"])
    func nothingIsAnimated(module: String) throws {
        let animating = /withAnimation|\.animation\(|\.transition\(|\.symbolEffect\(|NSAnimationContext|\.animator\(|CABasicAnimation|CASpringAnimation|phaseAnimator|keyframeAnimator/
        #expect(try Self.lines(of: module).filter { $0.text.contains(animating) }.map(\.place) == [])
    }

    /// Red, orange, yellow and green have too little contrast for words. A symbol may have them,
    /// beside words in the text's own colour.
    @Test func onlySymbolsAreColoured() throws {
        let coloured = try Self.lines(of: "AppUI").filter { $0.text.contains(/foregroundStyle\((\.(red|orange|yellow|green)|look\.colours\.(passed|caution|attention|failed))\)/) }
        #expect(!coloured.isEmpty)
        #expect(coloured.filter { !$0.text.contains("Image(systemName:") }.map(\.place) == [])
    }

    /// `DisclosureGroup` cannot be opened by a press from VoiceOver on macOS 27. `DisclosureRow` can.
    @Test func whatOpensAnswersAPress() throws {
        #expect(try Self.lines(of: "AppUI").filter { $0.text.contains("DisclosureGroup(") }.map(\.place) == [])
    }
}
