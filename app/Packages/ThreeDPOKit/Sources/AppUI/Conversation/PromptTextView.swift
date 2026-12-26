import AppKit
import Core
import SwiftUI

/// The prompt's text. It is an `NSTextView` for the system's own text services, for Return and
/// Shift-Return that respect an input method in the middle of a word, for the system's
/// completion list after `@`, and for files dropped or pasted into the text.
struct PromptTextView: NSViewRepresentable {
    let model: WindowModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let text = PromptNSTextView(usingTextLayoutManager: true)
        text.delegate = context.coordinator
        text.model = model
        text.isRichText = false
        // Undo is about the design, so typing leaves nothing to undo.
        text.allowsUndo = false
        text.font = .preferredFont(forTextStyle: .body)
        text.textColor = .labelColor
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textContainer?.widthTracksTextView = true
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = .width
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.setAccessibilityIdentifier("prompt")
        text.string = model.draft
        let scroll = NSScrollView()
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? PromptNSTextView else { return }
        if text.string != model.draft { text.string = model.draft }
        text.setAccessibilityLabel("Message to \(model.state.agent.displayName)")
        if model.promptWantsFocus {
            // The view may not be in the window yet when the inspector has just turned to it.
            DispatchQueue.main.async {
                guard model.promptWantsFocus, let window = text.window else { return }
                model.promptWantsFocus = false
                window.makeFirstResponder(text)
                text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
            }
        }
    }

    /// As tall as the text, between two lines and ten.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let font = NSFont.preferredFont(forTextStyle: .body)
        let line = ceil(NSLayoutManager().defaultLineHeight(for: font))
        let text = model.draft.hasSuffix("\n") ? model.draft + " " : model.draft
        let height = NSAttributedString(string: text, attributes: [.font: font])
            .boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin).height
        return CGSize(width: width, height: min(max(ceil(height), line * 2), line * 10))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let model: WindowModel
        init(model: WindowModel) { self.model = model }
        func textDidChange(_ notification: Notification) {
            guard let text = notification.object as? NSTextView else { return }
            model.draft = text.string
        }
    }
}

final class PromptNSTextView: NSTextView {
    weak var model: WindowModel?
    private var keyEvent: NSEvent?
    private var isCompleting = false

    // MARK: Return

    override func keyDown(with event: NSEvent) {
        keyEvent = event
        super.keyDown(with: event)
        keyEvent = nil
    }

    // Called only for a Return the input method did not take for itself.
    override func insertNewline(_ sender: Any?) {
        if keyEvent?.modifierFlags.contains(.shift) == true {
            super.insertNewline(sender)
        } else {
            model?.send()
        }
    }

    // MARK: Tab

    // Tab goes on to the next control, as in any other field, so that the keyboard alone can leave
    // the prompt. Option-Tab types a tab.
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(sender) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(sender) }

    // MARK: @ references

    /// The `@word` being typed at the caret, if there is one.
    private var mention: NSRange? {
        let caret = selectedRange()
        guard caret.length == 0 else { return nil }
        let before = (string as NSString).substring(to: caret.location)
        guard let match = before.firstMatch(of: /(?:^|\s)(@\w*)$/) else { return nil }
        let length = match.1.utf16.count
        return NSRange(location: caret.location - length, length: length)
    }

    override var rangeForUserCompletion: NSRange { mention ?? super.rangeForUserCompletion }

    override func completions(forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        let word = (string as NSString).substring(with: charRange)
        guard word.hasPrefix("@") else { return super.completions(forPartialWordRange: charRange, indexOfSelectedItem: index) }
        return references(matching: word.dropFirst())
    }

    private func references(matching query: Substring) -> [String] {
        let names = model?.state.parameters.map(\.name) ?? []
        return names.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }.map { "@\($0)" }
    }

    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal flag: Bool) {
        isCompleting = true
        super.insertCompletion(word, forPartialWordRange: charRange, movement: movement, isFinal: flag)
        isCompleting = false
    }

    /// Offers the list as soon as `@` is typed.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        guard !isCompleting, string as? String == "@", window?.isVisible == true, mention != nil,
              !references(matching: "").isEmpty else { return }
        complete(nil)
    }

    // MARK: files

    private func files(on pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL] }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(on: sender.draggingPasteboard).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        files(on: sender.draggingPasteboard).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        attach(from: sender.draggingPasteboard) || super.performDragOperation(sender)
    }

    override func paste(_ sender: Any?) {
        if !attach(from: .general) { super.paste(sender) }
    }

    /// Attaches the files on a pasteboard. False if it holds none.
    func attach(from pasteboard: NSPasteboard) -> Bool {
        let files = files(on: pasteboard)
        guard let model, !files.isEmpty else { return false }
        model.attach(files)
        return true
    }
}
