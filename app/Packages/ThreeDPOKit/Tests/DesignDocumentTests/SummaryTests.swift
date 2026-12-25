import Core
@testable import DesignDocument
import Foundation
import Testing
import TestSupport

/// What is said of a design without opening it.
@MainActor
@Suite struct SummaryTests {
    @Test func aSavedDesignIsSummedUpFromItsFile() throws {
        let folder = try Fixtures.temporaryFolder("summary")
        defer { try? FileManager.default.removeItem(at: folder) }
        let editor = DesignEditor()
        var measured = metrics(34, 2600)
        measured.slice = SliceSummary(seconds: 2940, grams: 36.2, metres: 11.93, layers: 60,
                                      presets: SlicePresets(machine: "m", process: "p", plate: "t"), filaments: [])
        editor.agentTurn("A clip for a cable", code: clip, metrics: metrics(30, 2500), files: [PackageLayout.Cached.stl: Data("first".utf8)])
        editor.agentTurn("Make it longer", code: clip + "\n", metrics: measured, preview: picture(),
                         files: [PackageLayout.Cached.stl: Data("stl".utf8), PackageLayout.Cached.step: Data("step".utf8)])
        let file = folder.appending(component: "Desk Clip.3dpo")
        try editor.package.fileWrapper().write(to: file, originalContentsURL: nil)

        let summary = try DesignSummary(contentsOf: file)
        #expect(summary.title == "Desk Clip")
        #expect(summary.about == "A clip for a cable")
        #expect(summary.iterations == 2)
        #expect(summary.picture?.isEmpty == false)
        #expect(!summary.isFromImportedModel)
        #expect(summary.line(in: .imperial, locale: Locale(identifier: "en_US")) == "1.34 × 0.63 × 0.51 in · 49 min · 36.2 g · 39.1 ft")
        #expect(summary.line(in: .metric, locale: Locale(identifier: "en_US")) == "34.00 × 16.00 × 12.95 mm · 49 min · 36.2 g · 11.93 m")

        let package = try DesignPackage(contentsOf: file)
        #expect(package.modelFile(.model) == Data("stl".utf8), "the part as it is now")
        #expect(package.modelFile(.cadModel) == Data("step".utf8))
        #expect(package.modelFile(.printFile) == nil)
    }

    @Test func aDesignWithNoPartSaysSo() {
        let package = DesignPackage(code: clip)
        #expect(DesignSummary(package, title: "New").line(in: .imperial) == "No part yet")
        #expect(package.modelFile(.model) == nil && package.modelFile(.cadModel) == nil)
        #expect(DesignSummary(package, title: "New").about == nil)
    }
}
