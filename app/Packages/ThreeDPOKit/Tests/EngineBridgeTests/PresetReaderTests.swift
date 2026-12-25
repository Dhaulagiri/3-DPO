import Core
import EngineBridge
import Foundation
import TestSupport
import Testing

@Suite struct PresetReaderTests {
    @Test func readsWhatEachPrinterCanBeSlicedWith() throws {
        let app = try Fixtures.temporaryFolder("presets")
        defer { try? FileManager.default.removeItem(at: app) }
        func write(_ path: String, _ json: String) throws {
            let file = app.appending(path: "Contents/Resources/profiles/BBL/\(path).json")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: file)
        }
        try write("machine/One", #"{"type": "machine_model", "name": "One", "nozzle_diameter": "0.4;0.2", "default_bed_type": "Textured PEI Plate", "not_support_bed_type": "Cool Plate;3D Effect Plate"}"#)
        try write("machine/One 0.4 nozzle", #"{"type": "machine", "name": "One 0.4 nozzle", "instantiation": "true", "nozzle_diameter": ["0.4"], "default_print_profile": "0.20mm Standard @BBL One", "default_filament_profile": ["PLA @BBL One"]}"#)
        try write("machine/base", #"{"type": "machine", "name": "base", "instantiation": "false"}"#)
        try write("process/a", #"{"name": "0.20mm Standard @BBL One", "instantiation": "true", "compatible_printers": ["One 0.4 nozzle"]}"#)
        try write("process/b", #"{"name": "base process", "instantiation": "false", "compatible_printers": ["One 0.4 nozzle"]}"#)
        try write("filament/deeper/a", #"{"name": "PLA @BBL One", "instantiation": "true", "compatible_printers": ["One 0.4 nozzle", "Two 0.4 nozzle"]}"#)
        try write("filament/broken", "not json")

        let catalogue = try #require(PresetReader.catalogue(bambuStudio: app))
        #expect(catalogue.models == [.init(name: "One", nozzles: ["0.2", "0.4"],
                                           plates: ["Textured PEI Plate", "High Temp Plate", "Engineering Plate", "Supertack Plate"],
                                           defaultPlate: "Textured PEI Plate")])
        #expect(catalogue.presets == ["One 0.4 nozzle": .init(
            processes: ["0.20mm Standard"], filaments: ["PLA"], defaultProcess: "0.20mm Standard", defaultFilament: "PLA")])
    }

    @Test func withoutBambuStudioThereIsNothingToRead() {
        #expect(PresetReader.catalogue(bambuStudio: URL(filePath: "/nowhere/Studio.app")) == nil)
    }

    /// The installed one, whose files are the ones that matter.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app"), "needs Bambu Studio"))
    func readsTheInstalledPresets() throws {
        let start = ContinuousClock.now
        let catalogue = try #require(PresetReader.catalogue(bambuStudio: URL(filePath: "/Applications/BambuStudio.app")))
        print("Bambu Studio's presets were read in \(ContinuousClock.now - start)")
        let settings = PrinterSettings(model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic")
        #expect(catalogue.fitted(settings) == settings)
        #expect(catalogue.model("Bambu Lab P2S")?.nozzles == ["0.2", "0.4", "0.6", "0.8"])
    }
}
