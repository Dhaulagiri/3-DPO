import AppKit
import AppUI
import Core

/// Works a design's window from inside the app: the menu commands, the buttons and the text field
/// a person would use, found the way an assistive program finds them. That needs no permission,
/// because the app is only asking itself. For launches that are watched and not clicked.
@MainActor
struct WindowDriver {
    let window: NSWindow

    /// Something the window can be asked to do.
    struct Control {
        /// What an assistive program reads out.
        var name: String
        var identifier: String
        /// What kind of control it is, as `NSAccessibility.Role` names it.
        var role: String
        var element: NSObject
    }

    // MARK: waiting

    /// True once `condition` holds, false if it did not within `limit`.
    @discardableResult
    static func wait(_ limit: Duration = .seconds(60), every pause: Duration = .milliseconds(50), for condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition(), .now < deadline { try? await Task.sleep(for: pause) }
        return condition()
    }

    // MARK: the menu bar

    static func menuItem(_ title: String, in menu: NSMenu? = NSApp.mainMenu) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.title == title, item.action != nil { return item }
            if let found = menuItem(title, in: item.submenu) { return found }
        }
        return nil
    }

    /// Chooses a menu command for this window. False if there is none of that name or it is greyed
    /// out. Undo and Redo are found by their action, because the system adds to their names.
    @discardableResult
    func choose(_ title: String) -> Bool {
        guard let item = Self.menuItem(title), let action = item.action else { return false }
        return send(item, action)
    }

    func choose(action: Selector) -> Bool {
        func find(_ menu: NSMenu?) -> NSMenuItem? {
            for item in menu?.items ?? [] {
                if item.action == action { return item }
                if let found = find(item.submenu) { return found }
            }
            return nil
        }
        guard let item = find(NSApp.mainMenu) else { return false }
        return send(item, action)
    }

    private func send(_ item: NSMenuItem, _ action: Selector) -> Bool {
        let targets: [NSResponder?] = [window, window.windowController]
        guard let target = targets.compactMap({ $0 }).first(where: { $0.responds(to: action) }) else { return false }
        if let validator = target as? any NSMenuItemValidation, !validator.validateMenuItem(item) { return false }
        return NSApp.sendAction(action, to: target, from: item)
    }

    // MARK: the controls

    var controls: [Control] {
        func ask(_ object: NSObject, _ message: String) -> Any? {
            let selector = NSSelectorFromString(message)
            return object.responds(to: selector) ? object.perform(selector)?.takeUnretainedValue() : nil
        }
        var found: [Control] = []
        func visit(_ object: Any, _ depth: Int) {
            guard depth < 60, let element = object as? NSObject else { return }
            let names = ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].compactMap { ask(element, $0) as? String }
            let name = names.first { !$0.isEmpty } ?? "", identifier = ask(element, "accessibilityIdentifier") as? String ?? ""
            if !name.isEmpty || !identifier.isEmpty { found.append(Control(name: name, identifier: identifier, role: ask(element, "accessibilityRole") as? String ?? "", element: element)) }
            for child in ask(element, "accessibilityChildren") as? [Any] ?? [] { visit(child, depth + 1) }
        }
        // What an assistive program sets on an app it reads; without it SwiftUI describes nothing.
        _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        visit(window, 0)
        return found
    }

    /// What each pop-up menu in the window is set to.
    var popUps: [String] {
        controls.filter { $0.role == NSAccessibility.Role.popUpButton.rawValue }.map(\.name)
    }

    var words: [String] { controls.map(\.name).filter { !$0.isEmpty } }

    enum Press: String {
        case press = "accessibilityPerformPress", increment = "accessibilityPerformIncrement"
    }

    func control(named name: String? = nil, identifier: String? = nil, _ press: Press = .press) -> NSObject? {
        controls.first {
            $0.element.responds(to: NSSelectorFromString(press.rawValue)) && (name == nil || $0.name == name)
                && (identifier == nil || $0.identifier == identifier)
        }?.element
    }

    /// Presses a button, or an arrow of a stepper. False if there is no such control.
    @discardableResult
    func press(_ name: String? = nil, identifier: String? = nil, _ press: Press = .press) -> Bool {
        guard let element = control(named: name, identifier: identifier, press) else { return false }
        Self.perform(press, on: element)
        return true
    }

    static func perform(_ press: Press, on element: NSObject) {
        _ = element.perform(NSSelectorFromString(press.rawValue))
    }

    /// Types into the prompt, replacing what is there. False if the prompt is not in the window.
    func type(prompt: String) -> Bool {
        func find(_ view: NSView?) -> NSTextView? {
            guard let view else { return nil }
            if let text = view as? NSTextView, text.accessibilityIdentifier() == "prompt" { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let field = find(window.contentView) else { return false }
        window.makeFirstResponder(field)
        field.selectAll(nil)
        field.insertText(prompt, replacementRange: field.selectedRange())
        return field.string == prompt
    }

    /// The faces of the part on screen, in the 3D view's order: those that have triangles.
    var faces: [NSObject] {
        guard let view = controls.first(where: { $0.name == "3D view" })?.element as? NSView else { return [] }
        return view.accessibilityChildren()?.compactMap { $0 as? NSObject } ?? []
    }

    /// Shows another part of what the inspector holds, a window's height at a time.
    func scrollInspector(toPage page: Int) {
        func find(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(find) }
        // The inspector is at the window's right edge, and its form is the longest thing there.
        let inspector = find(window.contentView!).filter { !$0.isHiddenOrHasHiddenAncestor }
            .max { $0.convert($0.bounds, to: nil).maxX * 10 + $0.bounds.height < $1.convert($1.bounds, to: nil).maxX * 10 + $1.bounds.height }
        guard let inspector, let document = inspector.documentView else { return }
        let shown = inspector.documentVisibleRect.height, most = max(document.bounds.height - shown, 0), top = min(Double(page) * shown * 0.8, most)
        document.scroll(CGPoint(x: 0, y: document.isFlipped ? top : most - top))
    }

    // MARK: pictures

    /// The design's window with the part in it, drawn by the app: not a picture of the screen.
    func picture() async throws -> Data? {
        guard let design = window.windowController as? DesignWindowController else { return nil }
        return try NSBitmapImageRep(cgImage: await design.pictureFromScreen()).representation(using: .png, properties: [:])
    }
}
