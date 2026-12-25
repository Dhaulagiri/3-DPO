import AppUI
import Core
import Foundation

/// Decides when the first-run message is shown. What it says is `AppUI`'s.
@MainActor
final class SetupCoordinator {
    private static let toldKey = "setupToldAbout"
    private var window: SetupWindowController?

    /// Shows what is missing. The window holds nothing up: designs open behind it.
    func showIfNeeded(defaults: UserDefaults = .standard) {
        let setup = AppSetup.shared
        let missing = Set(setup.report.missing)
        // Forgets a program that has since been found, so that it is said again if it goes.
        let told = Set((defaults.stringArray(forKey: Self.toldKey) ?? []).compactMap(ExternalTool.init)).intersection(missing)
        guard setup.needsSaying(told: told) else { return }
        // A launch with stand-ins is not the user being told.
        if setup.usesTools { defaults.set(missing.map(\.rawValue).sorted(), forKey: Self.toldKey) }
        let window = SetupWindowController(setup: setup)
        self.window = window
        window.showWindow(nil)
        window.window?.makeKeyAndOrderFront(nil)
    }
}
