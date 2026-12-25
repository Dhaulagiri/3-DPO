import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Lies over a row and lets it be dragged out of the window as a file.
///
/// SwiftUI's `draggable` has to have the file before it is known whether it may leave, and lets
/// the Finder move it. This makes the file when the drag begins and only ever gives a copy.
struct FileDragHandle: NSViewRepresentable {
    /// Whose icon is dragged.
    let fileExtension: String
    /// Makes the file. `nil` means there is nothing to drag, or that the user is being asked.
    let file: () -> URL?

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ handle: Handle, context: Context) {
        handle.fileExtension = fileExtension
        handle.file = file
    }

    final class Handle: NSView, NSDraggingSource {
        var fileExtension = ""
        var file: () -> URL? = { nil }
        private var press: NSPoint?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // The row under this one says what it is.
        override func isAccessibilityElement() -> Bool { false }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) { press = event.locationInWindow }
        override func mouseUp(with event: NSEvent) { press = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let press, hypot(event.locationInWindow.x - press.x, event.locationInWindow.y - press.y) >= 3 else { return }
            // Once for each press, whatever comes of it.
            self.press = nil
            guard let item = draggingItem(at: convert(press, from: nil)) else { return }
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingItem(at point: NSPoint) -> NSDraggingItem? {
            guard let url = file() else { return nil }
            let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: fileExtension) ?? .data)
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(NSRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48), contents: icon)
            return item
        }

        /// Dropped back on this app a file would be imported into the design it came from.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            Self.operations(context)
        }

        static func operations(_ context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? .copy : [] }
    }
}
