import Core
import Foundation
import TestSupport
import Testing

@Suite struct PrinterSettingsTests {
    static let file = """
        # The printer this project slices for.

        [printer]
        model = "Bambu Lab P2S"  # in the study
        nozzle = 0.4
        plate = 'Textured PEI Plate'

        [defaults]
        process = "0.20mm Standard"
        filament = "Bambu PLA Basic"

        [apps]
        bambu_studio = "/Applications/BambuStudio.app"

        """
    static let settings = PrinterSettings(
        model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic")

    @Test func readsTheFiveChoices() {
        #expect(PrinterSettings(toml: Self.file) == Self.settings)
        #expect(Self.settings.machine == "Bambu Lab P2S 0.4 nozzle")
        #expect(PrinterSettings(toml: "[printer]\nmodel = \"P2S\"\n") == nil)
        #expect(PrinterSettings(toml: "") == nil)
    }

    @Test func writesTheChoicesAndLeavesTheRest() {
        var settings = Self.settings
        settings.nozzle = "0.6"
        settings.filament = "Odd \"name\" \\ here"
        let written = settings.written(into: Self.file)
        #expect(PrinterSettings(toml: written) == settings)
        #expect(written.contains("# The printer this project slices for."))
        #expect(written.contains("model = \"Bambu Lab P2S\"  # in the study"))
        #expect(written.contains("nozzle = \"0.6\""))
        #expect(written.contains("[apps]\nbambu_studio = \"/Applications/BambuStudio.app\""))
        #expect(written.components(separatedBy: "\n").count == Self.file.components(separatedBy: "\n").count)
    }

    @Test(arguments: ["", "[printer]\nmodel = \"P2S\"\n", "[defaults]\nfilament = \"x\"\n\n[printer]\nplate = \"y\"\n\n[apps]\na = \"b\"\n"])
    func addsWhatIsMissing(file: String) {
        let written = Self.settings.written(into: file)
        #expect(PrinterSettings(toml: written) == Self.settings)
        #expect(written.components(separatedBy: "[printer]").count == 2 && written.components(separatedBy: "[defaults]").count == 2)
        #expect(Self.settings.written(into: written) == written)
    }

    @Test func aPartInOnePieceHasItsColourUnderDefaults() throws {
        var settings = Self.settings
        settings.colour = "#3A6EA5"
        let written = settings.written(into: Self.file)
        #expect(written.contains("filament = \"Bambu PLA Basic\"\ncolour = \"#3A6EA5\"\n"))
        #expect(PrinterSettings(toml: written) == settings)
        settings.colour = nil
        #expect(settings.written(into: written) == Self.settings.written(into: Self.file), "the line goes with the choice")
        #expect(PrinterSettings(toml: written.replacing("#3A6EA5", with: "blue")) == nil, "the toolkit would refuse it")
    }

    @Test func aSliceInAnotherColourIsNotOfTheseSettings() {
        var settings = Self.settings
        settings.colour = "#3A6EA5"
        func slice(_ colour: String?) -> SliceSummary {
            var summary = DesignFixtures.slice(minutes: 10, grams: 5)
            summary.filaments = [FilamentUsage(slot: 1, name: "Bambu PLA Basic", grams: 5, metres: 1.6, colour: colour)]
            summary.presets = SlicePresets(machine: settings.machine, process: settings.process, plate: settings.plate)
            return summary
        }
        #expect(settings.made(slice("#3A6EA5")))
        #expect(!settings.made(slice(nil)) && !settings.made(slice("#FFFFFF")))
        #expect(Self.settings.made(slice(nil)) && Self.settings.made(slice("#00AE42")), "without a choice any colour will do")
    }

    @Test func aFileThatSaysNothingOfSupportsHasNoneAndIsLeftAsItIs() {
        #expect(PrinterSettings(toml: Self.file)?.supports == .off)
        let unchanged = Self.settings.written(into: Self.file)
        #expect(!unchanged.contains("supports"))
        #expect(PrinterSettings(toml: Self.file.replacing("[defaults]", with: "[defaults]\nsupports = \"trees\"")) == nil, "the toolkit refuses it too")
    }

    @Test(arguments: Supports.allCases)
    func supportsAreWrittenAmongTheRest(supports: Supports) throws {
        var settings = Self.settings
        settings.supports = supports
        let file = Self.file.replacing("filament = \"Bambu PLA Basic\"", with: "supports = 'normal'  # for the shelf\nfilament = \"Bambu PLA Basic\"")
        let written = settings.written(into: file)
        #expect(PrinterSettings(toml: written) == settings)
        #expect(written.contains("supports = \"\(supports.rawValue)\"  # for the shelf\n"))
        #expect(written.contains("# The printer this project slices for.") && written.contains("  # in the study"))

        // Added where it belongs when it was not there, and then taken for off again.
        let added = settings.written(into: Self.file)
        #expect(PrinterSettings(toml: added) == settings)
        #expect(added.components(separatedBy: "\n").count == Self.file.components(separatedBy: "\n").count + (supports == .off ? 0 : 1))
        #expect(PrinterSettings(toml: Self.settings.written(into: added)) == Self.settings)
    }

    @Test @MainActor func aSliceWithOtherSupportsIsNotForTheseSettings() throws {
        var slice = DesignFixtures.slice(minutes: 10, grams: 5), wanted = Self.settings
        slice.supports = .tree
        #expect(!wanted.made(slice) && wanted.made(slice, asDesigned: true), "a designer's supports are the designer's")
        wanted.supports = .tree
        #expect(wanted.made(slice))
        wanted.supports = .normal
        #expect(!wanted.made(slice))
        #expect(slice.figures(in: .imperial).hasSuffix(" ft · with supports") && slice.figures(in: .metric).hasSuffix(" m · with supports"))
        slice.copies = 4
        #expect(slice.figures(in: .metric).hasSuffix(" m · 4 copies · with supports"))
        slice.copies = 1
        #expect(slice.copiesText == nil)

        // One saved before slices said so.
        slice.supports = nil
        #expect(try !String(decoding: JSONEncoder().encode(slice), as: UTF8.self).contains("supports"))
        let old = try JSONDecoder().decode(SliceSummary.self, from: JSONEncoder().encode(slice))
        #expect(Self.settings.made(old) && !wanted.made(old))
        #expect(!old.figures(in: .imperial).contains("supports"))
    }

    @Test func aFileThatSaysNothingOfQualityIsStandardAndIsLeftAsItIs() {
        #expect(PrinterSettings(toml: Self.file)?.quality == .standard)
        #expect(!Self.settings.written(into: Self.file).contains("quality"))
        #expect(PrinterSettings(toml: Self.file.replacing("[defaults]", with: "[defaults]\nquality = \"best\"")) == nil, "the toolkit refuses it too")
    }

    @Test(arguments: PrintQuality.allCases)
    func aQualityIsWrittenAndReadAgain(quality: PrintQuality) {
        var settings = Self.settings
        settings.quality = quality
        let written = settings.written(into: Self.file)
        #expect(PrinterSettings(toml: written) == settings && written.contains("quality = ") == (quality != .standard))
        #expect(PrinterSettings(toml: Self.settings.written(into: written)) == Self.settings)
    }

    @Test @MainActor func aSliceInAnotherQualityIsNotForTheseSettings() {
        var slice = DesignFixtures.slice(minutes: 10, grams: 5), wanted = Self.settings
        #expect(slice.quality == nil && wanted.made(slice), "one saved before there was a choice")
        wanted.quality = .strong
        #expect(!wanted.made(slice) && wanted.made(slice, asDesigned: true))
        slice.quality = .strong
        slice.presets.process = "0.20mm Strength @BBL A1"
        #expect(wanted.made(slice), "it has a process of its own")
        wanted.quality = .standard
        #expect(!wanted.made(slice))
    }

    @Test func aQualitysDetailsKeepLayersInMillimetres() {
        let offer = QualityOffer(.strong, layer: 0.2, walls: 5, infill: 30)
        #expect(offer.details == "0.20 mm layers, 5 walls, 30% infill" && offer.spokenDetails == "0.20 millimeter layers, 5 walls, 30% infill")
    }

    @Test func theColoursOfBodiesAreReadAndWritten() {
        var settings = Self.settings
        settings.bodies = [
            "dot": BodyChoice(colour: "#1A1A1A", filament: "Bambu PLA Matte"), "left eye": BodyChoice(colour: "#FFFFFF"),
            "rim": BodyChoice(filament: "Odd \"name\", { here }"),
        ]
        let written = settings.written(into: Self.file)
        #expect(PrinterSettings(toml: written) == settings)
        #expect(written.hasSuffix("""

            [bodies]
            dot = { colour = "#1A1A1A", filament = "Bambu PLA Matte" }
            "left eye" = { colour = "#FFFFFF" }
            rim = { filament = "Odd \\"name\\", { here }" }

            """))
        #expect(settings.written(into: written) == written)

        // One changed, one taken back, and one added. What a person wrote beside them stays.
        let byHand = written.replacing("\"#1A1A1A\", filament = \"Bambu PLA Matte\" }", with: "'#1a1a1a',filament='Bambu PLA Matte'}  # matte")
        #expect(PrinterSettings(toml: byHand) == settings)
        settings.bodies = ["dot": BodyChoice(colour: "#00FF00"), "rim": BodyChoice(), "nose": BodyChoice(colour: "#FF0000")]
        let changed = settings.written(into: byHand)
        #expect(changed.contains("[bodies]\ndot = { colour = \"#00FF00\" }  # matte\nnose = { colour = \"#FF0000\" }\n"))
        #expect(!changed.contains("eye") && !changed.contains("rim"))
        #expect(PrinterSettings(toml: Self.settings.written(into: changed)) == Self.settings)
    }

    @Test func whatTheToolkitWouldRefuseIsNoChoice() {
        for line in ["dot = \"#1A1A1A\"", "dot = { color = \"#1A1A1A\" }", "dot = { colour = \"black\" }", "dot = { filament = 3 }"] {
            let file = Self.file + "\n[bodies]\n\(line)\n"
            #expect(PrinterSettings(toml: file)?.bodies == [:])
            #expect(Self.settings.written(into: file) == Self.settings.written(into: Self.file) + "\n[bodies]\n\(line)\n")
        }
    }

    @Test func theSlotsOfTheAMSAreFourUnlessTheFileSaysOtherwise() {
        #expect(PrinterSettings(toml: Self.file)?.amsSlots == 4)
        #expect(!Self.settings.written(into: Self.file).contains("ams_slots"))
        var settings = Self.settings
        settings.amsSlots = 0
        let written = settings.written(into: Self.file)
        #expect(PrinterSettings(toml: written) == settings && written.contains("\nams_slots = 0\n"))
        #expect(PrinterSettings(toml: Self.settings.written(into: written)) == Self.settings)
        for wrong in ["-1", "\"many\"", "2.5"] {
            #expect(PrinterSettings(toml: Self.file.replacing("[printer]", with: "[printer]\nams_slots = \(wrong)")) == nil, "the toolkit refuses it too")
        }
    }

    @Test @MainActor func aSliceInOtherColoursIsNotForTheseSettings() throws {
        let slice = DesignFixtures.nameTagSlice
        var wanted = Self.settings
        #expect(wanted.made(slice))
        wanted.bodies = ["rim": BodyChoice(colour: "#FFA500"), "somebody else": BodyChoice(colour: "#000000")]
        #expect(wanted.made(slice), "the design's own colour, and a body it does not have")
        wanted.bodies = ["rim": BodyChoice(colour: "#0000FF")]
        #expect(!wanted.made(slice))
        wanted.bodies = ["rim": BodyChoice(filament: "Bambu PLA Matte")]
        #expect(!wanted.made(slice))
        wanted.bodies = [:]
        wanted.filament = "Bambu PETG HF"
        #expect(!wanted.made(slice), "every body is in the default filament")

        #expect(try JSONDecoder().decode(SliceSummary.self, from: JSONEncoder().encode(slice)) == slice)
        // One saved before slices said so.
        let old = DesignFixtures.slice(minutes: 10, grams: 5), saved = try JSONEncoder().encode(old)
        #expect(!String(decoding: saved, as: UTF8.self).contains("wasted") && !String(decoding: saved, as: UTF8.self).contains("bodies"))
        #expect(try JSONDecoder().decode(SliceSummary.self, from: saved) == old)
    }

    @Test @MainActor func knowsItsOwnSlices() {
        let slice = DesignFixtures.slice(minutes: 10, grams: 5)
        #expect(Self.settings.made(slice))
        for change in [\PrinterSettings.nozzle, \.plate, \.process, \.filament, \.model] {
            var other = Self.settings
            other[keyPath: change] = "0.20mm"
            #expect(!other.made(slice))
        }
    }

    @Test func aChangeOfPrinterBringsWhatGoesWithIt() {
        let catalogue = PrinterCatalogue(
            models: [
                .init(name: "Bambu Lab P2S", nozzles: ["0.4", "0.6"], plates: ["Textured PEI Plate"], defaultPlate: "Textured PEI Plate"),
                .init(name: "Bambu Lab A1", nozzles: ["0.2", "0.4"], plates: ["Cool Plate", "Textured PEI Plate"], defaultPlate: "Cool Plate"),
            ],
            presets: [
                "Bambu Lab P2S 0.6 nozzle": .init(
                    processes: ["0.30mm Standard @BBL P2S 0.6 nozzle"], filaments: ["Bambu PLA Basic @BBL P2S", "Twice @a", "Twice @b"],
                    defaultProcess: "0.30mm Standard @BBL P2S 0.6 nozzle", defaultFilament: "Twice @b"),
            ])
        #expect(catalogue.presets.values.first?.filaments == ["Bambu PLA Basic", "Twice @a", "Twice @b"])
        #expect(catalogue.presets.values.first?.defaultFilament == "Twice @b")
        var settings = Self.settings
        settings.nozzle = "0.6"
        #expect(catalogue.fitted(settings).process == "0.30mm Standard")
        #expect(catalogue.fitted(settings).filament == "Bambu PLA Basic")
        settings.model = "Bambu Lab A1"
        #expect(catalogue.fitted(settings).nozzle == "0.4")
        #expect(catalogue.fitted(settings).plate == "Textured PEI Plate")
        settings.model = "Something Else"
        #expect(catalogue.fitted(settings) == settings)
    }
}
