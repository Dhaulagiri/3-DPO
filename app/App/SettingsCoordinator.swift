import AppKit
import AppUI
import Core
import EngineBridge
import Observation

/// The Settings window's link to the rest of the app: which design is in front, and what a
/// choice in the window does to it.
@MainActor
final class SettingsCoordinator {
    private var window: SettingsWindowController?
    private var observers: [any NSObjectProtocol] = []
    private lazy var model = SettingsModel(setup: .shared) { [weak self] settings in
        self?.frontDesign?.session.setPrinter(settings)
        self?.follow()
    }

    func show() {
        if window == nil {
            window = SettingsWindowController(model: model)
            // The front design changes when another window comes forward, opens or closes.
            for name in [NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    // Later, when a closing window is no longer among the app's.
                    Task { @MainActor in self?.follow() }
                })
            }
        }
        readPresets()
        follow()
        window?.showWindow(nil)
        window?.window?.makeKeyAndOrderFront(nil)
    }

    /// The design whose window is nearest the front. Settings' own window is not a design's.
    private var frontDesign: Document? { NSApp.orderedDocuments.first as? Document }

    /// Shows the front design's printer, and does so again when its name or its agent's work changes.
    private func follow() {
        model.printer = withObservationTracking {
            frontDesign.map { document in
                SettingsModel.PrinterTarget(
                    design: document.session.state.title, settings: document.session.printer, isBusy: document.session.state.isTurnRunning)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    /// Bambu Studio's presets are a few thousand files, read once.
    private func readPresets() {
        guard model.catalogue == nil, case .found(let studio, _) = AppSetup.shared.report.tools[.bambuStudio] else { return }
        Task { model.catalogue = await Task.detached { PresetReader.catalogue(bambuStudio: studio) }.value }
    }
}
