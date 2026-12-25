import Core
import Foundation
import Observation

/// What the Settings window shows and what it can change. The app target fills it in and does
/// the changing; everything here is a value from Core.
@MainActor @Observable
public final class SettingsModel {
    /// The design whose printer the Printer tab shows: the front one.
    public struct PrinterTarget: Equatable, Sendable {
        public var design: String
        /// `nil` when the design's `printer.toml` lacks something.
        public var settings: PrinterSettings?
        /// An agent is at work on it, and its printer is left alone until it has finished.
        public var isBusy: Bool

        public init(design: String, settings: PrinterSettings?, isBusy: Bool = false) {
            self.design = design
            self.settings = settings
            self.isBusy = isBusy
        }
    }

    public let setup: AppSetup
    /// `nil` when no design is open.
    public var printer: PrinterTarget?
    /// What Bambu Studio has presets for. `nil` until it has been read, or without Bambu Studio.
    public var catalogue: PrinterCatalogue?
    public private(set) var units: DisplayUnits

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let setPrinter: (PrinterSettings) -> Void

    /// - Parameters:
    ///   - defaults: Where the units are kept. Open windows watch it.
    ///   - setPrinter: Slices the front design for another printer from now on.
    public init(setup: AppSetup, defaults: UserDefaults = .standard, setPrinter: @escaping (PrinterSettings) -> Void) {
        self.setup = setup
        self.defaults = defaults
        self.setPrinter = setPrinter
        units = .saved(in: defaults)
    }

    func choose(_ units: DisplayUnits) {
        guard units != self.units else { return }
        self.units = units
        units.save(in: defaults)
    }

    /// Changes one of the front design's five presets, and with it any other that does not go
    /// with the new one: a preset belongs to one printer and nozzle.
    func choose(_ value: String, for field: WritableKeyPath<PrinterSettings, String>) {
        guard let printer, !printer.isBusy, var settings = printer.settings, settings[keyPath: field] != value else { return }
        settings[keyPath: field] = value
        use(settings)
    }

    func choose(_ supports: Supports) {
        guard let printer, !printer.isBusy, var settings = printer.settings else { return }
        settings.supports = supports
        use(settings)
    }

    /// - Parameter slots: How many filaments the printer can change between. None without an AMS.
    func choose(amsSlots slots: Int) {
        guard let printer, !printer.isBusy, var settings = printer.settings, settings.amsSlots != slots else { return }
        settings.amsSlots = slots
        use(settings)
    }

    /// Gives a design whose settings cannot be read the usual ones.
    func useUsualPrinter() {
        guard let printer, !printer.isBusy else { return }
        use(.usual)
    }

    private func use(_ settings: PrinterSettings) {
        let fitted = catalogue?.fitted(settings) ?? settings
        printer?.settings = fitted
        setPrinter(fitted)
    }
}

extension PrinterSettings {
    /// What a design is sliced for when nothing else says.
    public static let usual = PrinterSettings(
        model: "Bambu Lab P2S", nozzle: "0.4", plate: "Textured PEI Plate", process: "0.20mm Standard", filament: "Bambu PLA Basic")
}
