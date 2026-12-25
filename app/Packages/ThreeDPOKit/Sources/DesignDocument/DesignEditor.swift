import Core
import Foundation

/// The changes a user can undo. Each one adds one iteration to the package and registers one
/// undo step. Undo moves the head back and never deletes a record, so an undone iteration can
/// still be reached from the history list after redo is gone.
@MainActor
public final class DesignEditor {
    public let package: DesignPackage
    public let undoManager: UndoManager

    /// In the app, `undoManager` is the document's own.
    public init(package: DesignPackage, undoManager: UndoManager) {
        self.package = package
        self.undoManager = undoManager
    }

    // The undo manager does not keep its targets alive, and it outlives an editor that is
    // replaced when the document is read again.
    isolated deinit { undoManager.removeAllActions(withTarget: self) }

    /// Records a finished agent turn, parameter change or import. Values tried while a control is
    /// being dragged are not recorded; record the last one when the drag ends. The marker for
    /// the iteration is added to the conversation after whatever is there already.
    ///
    /// `actionName` completes "Undo …" in the Edit menu, such as "Change WIDTH".
    @discardableResult
    public func record(_ new: NewIteration, actionName: String? = nil) -> Iteration {
        undoable(actionName ?? new.kind.actionName) { package.commit(new) }
    }

    /// Goes back to an earlier iteration by adding a new one with its code on top. Nothing is
    /// removed. `nil` if there is no such iteration or its code is missing.
    @discardableResult
    public func restore(_ id: Iteration.ID) -> Iteration? {
        guard let old = package.iteration(id), let code = package.code(of: id), let number = package.number(of: id) else { return nil }
        let new = NewIteration(
            kind: .restore, summary: "Went back to #\(number)", code: code, parameters: old.parameters, metrics: old.metrics)
        return undoable("Go Back to #\(number)") { package.commit(new, restoredFrom: id) }
    }

    /// Brings back the state of an old system Version as a step on top, so that restoring one in
    /// the Versions browser never shortens the history. Call it on the
    /// editor that was open before the restore, with the package read from the restored file.
    ///
    /// The conversation, printer settings and source model stay as they are now. The next save
    /// writes the whole package, because the one on disk is no longer the one this was read from.
    @discardableResult
    public func restoreVersion(_ version: DesignPackage) -> Iteration {
        package.detachFromDisk()
        if let head = version.head, let known = restore(head) { return known }
        let old = version.head.flatMap(version.iteration)
        let new = NewIteration(
            kind: .restore, summary: "Went back to an earlier version", code: version.code,
            parameters: old?.parameters ?? [:], metrics: old?.metrics,
            preview: version.head.flatMap { head in version.preview(of: head).map { PreviewImage(stored: $0, dark: version.darkPreview(of: head)) } })
        return undoable("Restore Version") { package.commit(new) }
    }

    // MARK: undo

    private struct Point: Sendable {
        var head: Iteration.ID?
        var code: String
    }

    private var here: Point { Point(head: package.head, code: package.code) }

    /// Makes one undo step of a choice kept beside the code, such as a body's colour, that has just
    /// been made. It is no iteration: the code and the history stay as they are.
    ///
    /// - Parameter apply: Puts the design at either of the two again.
    public func recordChoice<Choice: Sendable>(_ name: String, from: Choice, to: Choice, apply: @escaping @MainActor (Choice) -> Void) {
        asOneStep { registerChoice(name, from: from, to: to, apply: apply) }
    }

    private func registerChoice<Choice: Sendable>(_ name: String, from: Choice, to: Choice, apply: @escaping @MainActor (Choice) -> Void) {
        undoManager.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                editor.registerChoice(name, from: to, to: from, apply: apply)
                editor.package.append(TranscriptItem(.note("\(editor.undoManager.isUndoing ? "Undid" : "Redid") \(name).")))
                apply(from)
            }
        }
        undoManager.setActionName(name)
    }

    private func undoable(_ name: String, _ change: () -> Iteration) -> Iteration {
        let before = here
        let iteration = change()
        asOneStep { registerMove(from: here, to: before, name: name) }
        return iteration
    }

    private func asOneStep(_ register: () -> Void) {
        // Two iterations recorded in one pass of the run loop must still be two undo steps.
        let groupsByEvent = undoManager.groupsByEvent
        if undoManager.groupingLevel == 0 { undoManager.groupsByEvent = false }
        undoManager.beginUndoGrouping()
        register()
        undoManager.endUndoGrouping()
        undoManager.groupsByEvent = groupsByEvent
    }

    private func registerMove(from: Point, to: Point, name: String) {
        undoManager.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                editor.registerMove(from: to, to: from, name: name)
                // The log is not undone with the design: the agent should learn that its change
                // was rejected.
                let verb = editor.undoManager.isUndoing ? "Undid" : "Redid"
                editor.package.moveHead(to: to.head, code: to.code, note: "\(verb) \(name).")
            }
        }
        undoManager.setActionName(name)
    }
}

extension IterationKind {
    fileprivate var actionName: String {
        switch self {
        case .agent: "Agent Change"
        case .tweak: "Parameter Change"
        case .restore: "Go Back"
        case .imported: "Import Model"
        }
    }
}
