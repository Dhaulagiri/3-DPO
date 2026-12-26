import AppKit
import Core

/// The question asked before a design made from someone else's model leaves the app by a command
/// for sharing or exporting it, when the model's licence does not allow a changed version to be
/// shared or is not known.
///
/// Every such command asks through `confirm`. It is a warning and not a lock: the user may have
/// the designer's permission, or be exporting for themselves.
@MainActor
public struct SharingWarning {
    /// What the user asked for, as the button says it.
    public enum Action: String {
        case export = "Export", share = "Share"
        /// Asked in place of a drag, which has to be done again once it is allowed.
        case drag = "Allow Dragging"
    }

    public let title: String
    public let message: String

    /// `nil` when there is nothing to warn of: the design is the user's own, or the licence allows it.
    ///
    /// A design that is printed with it goes where the file goes, so its license counts as well.
    public init?(for state: DesignState) {
        if let own = SharingWarning(source: state.source, terms: state.sourceTerms) {
            self = own
        } else if let other = state.added.lazy.compactMap({ SharingWarning(source: $0.source, terms: state.addedTerms[$0.id], printedWith: $0.name) }).first {
            self = other
        } else {
            return nil
        }
    }

    /// - Parameter added: The name of a design printed with this one, when the model is what that design is made from.
    public init?(source: SourceAttribution?, terms: LicenceTerms?, printedWith added: String? = nil) {
        guard let source else { return nil }
        let words = LicenceWords(source: source, terms: terms)
        guard !words.terms.allowsSharingRemix else { return nil }
        let model = source.title.map { "“\($0)”" } ?? "the imported model"
        if let added {
            title = words.terms.sharing == .unknown
                ? "“\(added)”, which is printed with this design, is made from \(model), which may not be yours to share"
                : "The license of \(model), which “\(added)” is made from, does not let you share this design with it"
        } else {
            title = words.terms.sharing == .unknown
                ? "This design is made from \(model), which may not be yours to share"
                : "The license of \(model) does not let you share this design"
        }
        var parts = [(added.map { "“\($0)” is" } ?? "It is") + " made from a model" + (source.designer.map { " by \($0)" } ?? "") + ". License: \(words.name)."]
        parts.append(words.lines.joined(separator: " "))
        parts.append("Go on only if this is for your own use, or you have the designer’s permission.")
        message = parts.joined(separator: "\n\n")
    }

    /// What a shortcut says in place of asking. It has nobody to ask, so it does not go on.
    public var refusal: String {
        "\(title). A shortcut cannot ask you about that, so nothing was exported. Do it in the design’s window, which shows the license and lets you decide."
    }

    /// Return and Escape both leave without sharing.
    func alert(_ action: Action) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "\(action.rawValue) Anyway")
        return alert
    }

    /// Goes on at once if there is nothing to warn of, and otherwise only if the user says so.
    public static func confirm(_ action: Action, of state: DesignState, over window: NSWindow, then goOn: @escaping @MainActor () -> Void) {
        confirm(action, of: state, asking: { alert, answer in alert.beginSheetModal(for: window, completionHandler: answer) }, then: goOn)
    }

    /// `ask` shows the alert, so that a test can answer it without a sheet on screen.
    static func confirm(
        _ action: Action, of state: DesignState, asking ask: (NSAlert, @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> Void,
        then goOn: @escaping @MainActor () -> Void
    ) {
        guard let warning = SharingWarning(for: state) else { return goOn() }
        ask(warning.alert(action)) { response in
            if response == .alertSecondButtonReturn { goOn() }
        }
    }
}
