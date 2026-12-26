import Core
import Foundation
import simd
import TestSupport
import Testing

@Suite struct PrintLayersTests {
    private let two = [PrintLayers.Layer(z: 0.2), PrintLayers.Layer(z: 0.5, changes: [2], pause: true)]
    private let lines = [
        PrintLayers.Line(from: [10, 20], to: [30, 20], layer: 0), PrintLayers.Line(from: [30, 20], to: [30, 60], layer: 1),
        PrintLayers.Line(from: [90, 20], to: [90, 60], layer: 1, kind: .support, filament: 2),
    ]

    @Test func whatIsWrittenIsRead() throws {
        let print = try PrintLayers(data: PrintLayers(layers: two, lines: lines, insideEvery: 3).data)
        #expect(print.lineCount == 3 && print.layers.map(\.start) == [0, 1] && print.layers.map(\.count) == [1, 2])
        #expect(print.layers[1].changes == [2] && print.layers[1].pause && print.layers.map(\.supports) == [false, true])
        #expect(print.lines(through: 0) == 1 && print.lines(through: 1) == 3)
        #expect(print.height(through: 1) == 0.5 && abs(print.thickness(of: 1) - 0.3) < 1e-9 && print.thickness(of: 0) == 0.2)
        #expect(print.bounds == .init(low: [10, 20], high: [90, 60]))
        #expect(print.object.high.x < 31, "the support is not the object")
        #expect(print.filaments == [1, 2] && print.kinds == [.wall, .support] && print.insideEvery == 3 && print.isSimplified)
        let x = print.withLineBytes { $0.loadUnaligned(fromByteOffset: 16 + 4, as: UInt16.self) }
        #expect(abs(print.origin.x + Float(x) * print.unit - 30) < 0.01)
    }

    /// The same bytes with some of the header's text replaced by as much other text.
    private func changed(_ text: String, to other: String) throws -> Data {
        var data = try PrintLayers(layers: two, lines: lines).data
        #expect(text.utf8.count == other.utf8.count)
        data.replaceSubrange(try #require(data.firstRange(of: Data(text.utf8))), with: Data(other.utf8))
        return data
    }

    @Test(arguments: [
        ("\"lineCount\":3", "\"lineCount\":4"), ("\"start\":1", "\"start\":2"), ("\"count\":2", "\"count\":9"), ("\"count\":1", "\"count\":0"),
        ("\"changes\":[2]", "\"changes\":[0]"), ("\"z\":0.5", "\"z\":-.5"), ("\"z\":0.5", "\"z\":9e9"), ("\"insideEvery\":1", "\"insideEvery\":0"),
        ("\"origin\":[10,20]", "\"origin\":[1e9,0]"), ("\"filaments\":[1,2]", "\"filaments\":[1,0]"), ("PKLR", "PKVM"), ("PKLR\u{1}", "PKLR\u{2}"),
    ])
    func aFileThatDoesNotAddUpIsRefused(text: String, other: String) throws {
        let data = try changed(text, to: other)
        #expect(throws: PrintLayers.FormatError.self) { try PrintLayers(data: data) }
    }

    @Test func aLineInTheWrongLayerOrOfNoKindIsRefused() throws {
        let good = try PrintLayers(layers: two, lines: lines).data
        #expect(throws: Never.self) { try PrintLayers(data: good) }
        for (fromEnd, value) in [(8, UInt8(7)), (2, 6), (1, 0), (1, 65)] {
            var data = good
            data[data.count - fromEnd] = value
            #expect(throws: PrintLayers.FormatError.self) { try PrintLayers(data: data) }
        }
        for count in [0, 3, 11, 40, good.count - 1] {
            #expect(throws: PrintLayers.FormatError.self) { try PrintLayers(data: good.prefix(count)) }
        }
    }

    @Test func aFixtureStandsInForASlicedBox() {
        let print = LayerFixtures.box(size: [40, 20, 10], copies: [[0, 0], [-46, 0]], topFrom: 8, supportsTo: 5)
        #expect(print.layers.count == 50)
        #expect(simd_distance(print.object.low, [62, 118]) < 0.01 && simd_distance(print.object.high, [148, 138]) < 0.01)
        #expect(print.bounds.high.x > 148 && print.layers.filter(\.supports).count == 25)
        #expect(print.layers.firstIndex { !$0.changes.isEmpty } == 40)
    }
}
