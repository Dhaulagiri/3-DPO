import AppKit

/// What Copy and Paste in the Edit menu do while the 3D view has the keyboard. Anywhere else, such as
/// in a text field, they are that view's own.
@MainActor
public struct ViewportClipboard {
    /// Asked each time a menu opens or its key is pressed.
    public var canCopy: () -> Bool = { false }
    public var canPaste: () -> Bool = { false }
    public var onCopy: () -> Void = {}
    public var onPaste: () -> Void = {}

    public init() {}
}

extension ViewportSurface: NSMenuItemValidation {
    @objc func copy(_ sender: Any?) { if clipboard.canCopy() { clipboard.onCopy() } }
    @objc func paste(_ sender: Any?) { if clipboard.canPaste() { clipboard.onPaste() } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): clipboard.canCopy()
        case #selector(paste(_:)): clipboard.canPaste()
        default: true
        }
    }
}
