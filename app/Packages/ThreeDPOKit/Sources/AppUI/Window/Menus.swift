import AppKit
import Core

/// Answers the Settings… menu item. The app delegate adopts this once there is a settings window
/// (`Settings/`); until something in the responder chain does, the item is greyed out.
@MainActor @objc public protocol SettingsPresenting {
    func showSettings(_ sender: Any?)
}

/// Answers About 3-DPO, so that the app can say which commit it was built from.
@MainActor @objc public protocol AboutPresenting {
    func showAbout(_ sender: Any?)
}

/// Answers Check for Updates…. Only a released app adopts it, so in any other the item is greyed out.
@MainActor @objc public protocol UpdateChecking {
    func checkForUpdates(_ sender: Any?)
}

/// The menu bar. Commands go to the front window through the responder chain, so there is one
/// menu bar for every document.
@MainActor
public enum MainMenu {
    /// Builds the whole menu bar.
    /// - Parameters:
    ///   - documentItems: the top of the File menu: New, Open, Save, Duplicate, Revert and so on.
    ///   - undoItems: the top of the Edit menu: Undo and Redo.
    public static func make(documentItems: [NSMenuItem] = [], undoItems: [NSMenuItem] = []) -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            menu.items = items
            item.submenu = menu
            bar.addItem(item)
        }
        add("3-DPO", appItems())
        add("File", documentItems + [shareItem(), .separator()] + [Command.importModel, .printWith, .splitIntoPieces, .sendToBambuConnect].map(item))
        add("Edit", undoItems + (undoItems.isEmpty ? [] : [.separator()]) + editItems())
        add("View", viewItems())
        add("Part", [
            item(.askAboutThis), item(.nextFace), item(.previousFace), item(.clearSelection), .separator(),
            item(.placePins), item(.pinSelection), item(.nextPin), item(.previousPin), item(.movePin), item(.removePin), .separator(),
            item(.resize), .separator(),
            item(.goBack), item(.restoreShown), item(.returnToCurrent), item(.keepShown),
        ])
        add("Agent", [
            item(.send), item(.stop), .separator(), item(.allow), item(.deny), .separator(),
            item(.attach), item(.planFirst), item(.goAhead), .separator(), item(.useClaude), item(.useCodex),
        ])
        add("Window", [
            standard("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            standard("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
            standard("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), "\u{19}", .control),
            standard("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), "\t", .control),
            standard("Move Tab to New Window", #selector(NSWindow.moveTabToNewWindow(_:))),
            standard("Merge All Windows", #selector(NSWindow.mergeAllWindows(_:))), .separator(),
            standard("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        add("Help", [])
        return bar
    }

    /// Builds the menu bar and makes it the app's, with the Services, Window and Help menus the
    /// system fills in.
    public static func install(in app: NSApplication, documentItems: [NSMenuItem] = [], undoItems: [NSMenuItem] = []) {
        let bar = make(documentItems: documentItems, undoItems: undoItems)
        app.mainMenu = bar
        app.servicesMenu = bar.items.first?.submenu?.item(withTitle: "Services")?.submenu
        app.windowsMenu = bar.item(withTitle: "Window")?.submenu
        app.helpMenu = bar.item(withTitle: "Help")?.submenu
    }

    static func item(_ command: Command) -> NSMenuItem {
        let item = NSMenuItem(title: command.title, action: #selector(DesignWindowController.performDesignCommand(_:)),
                              keyEquivalent: command.shortcut?.key ?? "")
        item.keyEquivalentModifierMask = command.shortcut?.modifiers ?? []
        item.representedObject = command.rawValue
        item.image = command.symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        return item
    }

    /// The design's files, each shared through the system's share menu. The system would put a menu of
    /// its own here, which knows only the document and asks nothing before it goes.
    static func shareItem() -> NSMenuItem {
        let share = NSMenuItem(title: "Share", action: nil, keyEquivalent: "")
        share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        share.submenu = NSMenu(title: "Share")
        share.submenu?.items = Command.sharing.map(item)
        return share
    }

    private static func standard(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func appItems() -> [NSMenuItem] {
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        services.submenu = NSMenu(title: "Services")
        return [
            standard("About 3-DPO", #selector(AboutPresenting.showAbout(_:))),
            standard("Check for Updates…", #selector(UpdateChecking.checkForUpdates(_:))), .separator(),
            standard("Settings…", #selector(SettingsPresenting.showSettings(_:)), ","), .separator(),
            services, .separator(),
            standard("Hide 3-DPO", #selector(NSApplication.hide(_:)), "h"),
            standard("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            standard("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
            standard("Quit 3-DPO", #selector(NSApplication.terminate(_:)), "q"),
        ]
    }

    private static func editItems() -> [NSMenuItem] {
        [
            standard("Cut", #selector(NSText.cut(_:)), "x"),
            standard("Copy", #selector(NSText.copy(_:)), "c"),
            standard("Paste", #selector(NSText.paste(_:)), "v"),
            standard("Delete", #selector(NSText.delete(_:))),
            standard("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]
    }

    private static func viewItems() -> [NSMenuItem] {
        [
            item(.toggleSidebar), item(.toggleInspector), .separator(),
            item(.showConversation), item(.showDesign), .separator(),
            item(.zoomIn), item(.zoomOut), item(.zoomToFit), .separator(),
            item(.viewTop), item(.viewFront), item(.viewRight), item(.viewIsometric), .separator(),
            item(.showLayers), item(.nextLayer), item(.previousLayer), .separator(),
            standard("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", [.command, .option]),
            standard("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:))), .separator(),
            // The system adds these to a menu bar from a nib or from SwiftUI, and not to this one.
            standard("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:))),
            standard("Show All Tabs", #selector(NSWindow.toggleTabOverview(_:)), "\\", [.command, .shift]), .separator(),
            standard("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]
    }
}
