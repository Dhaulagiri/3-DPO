import Core
import Foundation

/// Reads which printers, processes and filaments the installed Bambu Studio has presets for. It
/// reads the preset files inside the application, as the toolkit does (`presets.py`), and starts
/// nothing. There are a few thousand, so call it off the main thread.
public enum PresetReader {
    /// The bed types the slicer accepts, and the longer names some printers' files call them by.
    private static let plates: [(name: String, alsoCalled: String?)] = [
        ("Textured PEI Plate", nil), ("High Temp Plate", "Smooth PEI Plate / High Temp Plate"), ("Engineering Plate", nil),
        ("Cool Plate", nil), ("Supertack Plate", "Cool Plate SuperTack"),
    ]

    /// `nil` when Bambu Studio is not there or has no presets where they should be.
    public static func catalogue(bambuStudio: URL) -> PrinterCatalogue? {
        let folder = bambuStudio.appending(path: "Contents/Resources/profiles/BBL")
        let machines = presets(in: folder.appending(component: "machine"))
        let models = machines.filter { $0.type == "machine_model" }.map { model in
            let refused = Set((model.not_support_bed_type ?? "").components(separatedBy: ";"))
            return PrinterCatalogue.Model(
                name: model.name, nozzles: (model.nozzle_diameter?.all ?? []).flatMap { $0.components(separatedBy: ";") }.sorted(),
                plates: plates.filter { !refused.contains($0.name) && !refused.contains($0.alsoCalled ?? $0.name) }.map(\.name),
                defaultPlate: model.default_bed_type)
        }
        guard !models.isEmpty else { return nil }
        func byMachine(_ kind: String) -> [String: [String]] {
            var names: [String: [String]] = [:]
            for preset in presets(in: folder.appending(component: kind)) where preset.instantiation == "true" {
                for machine in preset.compatible_printers ?? [] { names[machine, default: []].append(preset.name) }
            }
            return names
        }
        let (processes, filaments) = (byMachine("process"), byMachine("filament"))
        var known: [String: PrinterCatalogue.Presets] = [:]
        for machine in machines where machine.type != "machine_model" && machine.instantiation == "true" {
            known[machine.name] = PrinterCatalogue.Presets(
                processes: processes[machine.name] ?? [], filaments: filaments[machine.name] ?? [],
                defaultProcess: machine.default_print_profile, defaultFilament: machine.default_filament_profile?.all.first)
        }
        return PrinterCatalogue(models: models.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, presets: known)
    }

    private struct Preset: Decodable {
        var name: String
        var type: String?
        var instantiation: String?
        var compatible_printers: [String]?
        var nozzle_diameter: OneOrMore?
        var default_bed_type: String?
        var not_support_bed_type: String?
        var default_print_profile: String?
        var default_filament_profile: OneOrMore?
    }

    /// A value written as a string in one kind of preset and as a list in another.
    private struct OneOrMore: Decodable {
        var all: [String]
        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            all = try (try? container.decode([String].self)) ?? [container.decode(String.self)]
        }
    }

    private static func presets(in folder: URL) -> [Preset] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let decoder = JSONDecoder()
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            (try? Data(contentsOf: file)).flatMap { try? decoder.decode(Preset.self, from: $0) }
        }
    }
}
