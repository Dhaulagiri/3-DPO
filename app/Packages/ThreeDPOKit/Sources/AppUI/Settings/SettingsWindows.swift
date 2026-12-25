import AppKit
import SwiftUI

/// The Settings window: one toolbar tab for each `SettingsTab`, and as tall as the tab shown.
@MainActor
public final class SettingsWindowController: NSWindowController {
    public init(model: SettingsModel) {
        let tabs = TitledTabs()
        tabs.tabStyle = .toolbar
        for tab in SettingsTab.allCases {
            let controller = NSHostingController(rootView: tab.view(model))
            controller.sizingOptions = .preferredContentSize
            controller.title = tab.title
            let item = NSTabViewItem(viewController: controller)
            item.identifier = tab.rawValue
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow.panel(showing: tabs)
        window.toolbarStyle = .preference
        window.title = SettingsTab.allCases[0].title
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var tabs: NSTabViewController? { contentViewController as? NSTabViewController }

    /// The tabs' names, and which is shown.
    public var tabTitles: [String] { tabs?.tabViewItems.map(\.label) ?? [] }

    func select(_ tab: SettingsTab) {
        tabs?.selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab)!
    }
}

/// Tabs that give their window the name of the one shown, as Settings windows on the Mac do.
private final class TitledTabs: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        if let item { view.window?.title = item.label }
    }
}

/// The first-run message, in a window of its own that holds nothing else up.
@MainActor
public final class SetupWindowController: NSWindowController {
    private let setup: AppSetup

    /// - Parameter tallest: How tall it may be before it scrolls. The screen decides, unless given.
    public init(setup: AppSetup, tallest: CGFloat? = nil) {
        self.setup = setup
        let content = NSHostingController(rootView: AnyView(EmptyView()))
        content.sizingOptions = .preferredContentSize
        let window = NSWindow.panel(showing: content)
        window.title = "Set Up 3-DPO"
        super.init(window: window)
        content.rootView = AnyView(SetupView(setup: setup, tallest: tallest ?? (NSScreen.main?.visibleFrame.height ?? 800) - 40) { [weak window] in window?.close() })
        window.setContentSize(content.view.fittingSize)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// What it shows now, drawn by the app in a window that is never put on screen: not a picture
    /// of the screen, which would need permission.
    public func pictureOffScreen(dark: Bool) async throws -> CGImage {
        let twin = SetupWindowController(setup: setup).window!
        twin.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        for _ in 0..<6 {
            twin.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
        }
        return try DesignWindowController.drawing(of: twin)
    }
}

private extension NSWindow {
    /// A titled window of the size of its content, which is not one of the designs' tabs and is
    /// not brought back at the next launch. All of it is the look's paper, up to its top. It is made only when it is first shown.
    static func panel(showing content: NSViewController) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.contentViewController = content
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Look.standard.colours.panel.nsColor
        return window
    }
}
