import Foundation

/// Everything a design's window can ask for. `Session` implements it; views call it and watch
/// `DesignState` for the result. No method returns a value or throws: an outcome, including a
/// failure, shows up in the state and the transcript.
@MainActor
public protocol DesignActions: AnyObject {
    // MARK: conversation

    /// Sends a prompt to the selected agent, with the current selection attached if there is one.
    func send(_ prompt: Prompt)
    /// Stops the running turn.
    func stop()
    func answer(permission id: String, with answer: PermissionAnswer)
    /// Chooses the agent the next prompt goes to. A different agent starts a new conversation.
    func selectAgent(_ agent: AgentKind)

    // MARK: the part

    /// Sets a parameter. The part rebuilds live, and after a short pause the change becomes one
    /// iteration. Ignored while `DesignState.parametersLocked` is true.
    func setParameter(_ name: String, to value: ParameterValue)
    /// Selects the face that was clicked, or clears the selection with `nil`.
    func selectFace(_ pick: FacePick?)

    // MARK: history

    /// Goes back one iteration. This adds a restore iteration on top; nothing is removed.
    func goBack()
    /// Makes an earlier iteration current again, as a new iteration on top.
    func restore(_ iteration: Iteration.ID)
    /// Shows an earlier iteration in the 3D view without changing the design, or returns to the
    /// current part with `nil`.
    func preview(_ iteration: Iteration.ID?)
    func setPinned(_ pinned: Bool, for iteration: Iteration.ID)

    // MARK: model files

    /// Brings a model file the user chose or dropped into the design as an imported iteration.
    func importModel(from file: URL)
    /// Records the model's page link the user pasted, or clears it with `nil`.
    func setSourcePageLink(_ link: String?)
    /// Measures an imported model, which sets `DesignState.measurement`, or changes it, which
    /// makes one iteration. Sizes are in millimetres. Ignored while `parametersLocked` is true.
    func changeModel(_ operation: MeshOperation)
    /// Chooses whose settings an imported project is sliced with, and slices it.
    func chooseProjectSettings(_ settings: ProjectSettings)

    // MARK: printing

    /// Chooses what holds up the design's overhangs, and builds and slices it again. Saved with
    /// the design; not an iteration or an undo step. Ignored during a turn, and while an imported
    /// project is printed with its designer's settings.
    func setSupports(_ supports: Supports)
    /// Slices the current part if its figures are stale and sets `DesignState.printFile`. It
    /// stops there. Opening Bambu Connect is a separate click that goes through a `LinkOpener`,
    /// and nothing in the app sends a job to the printer.
    func preparePrintFile()
}

/// What the prompt field sends.
public struct Prompt: Hashable, Sendable {
    public var text: String
    /// Files the user attached or dropped onto the field.
    public var attachments: [URL]
    /// Plan mode: the agent proposes what it would do and changes nothing until told to go on.
    public var planFirst: Bool

    public init(_ text: String, attachments: [URL] = [], planFirst: Bool = false) {
        self.text = text
        self.attachments = attachments
        self.planFirst = planFirst
    }
}

/// Opens a link in another app. This is the only way the app reaches Bambu Connect. The real
/// opener is created in the app target and nowhere else; every test gets the fake in TestSupport,
/// so no test can open a `bambu-connect://` link.
@MainActor
public protocol LinkOpener: AnyObject {
    /// Returns false if nothing could open the link.
    @discardableResult
    func open(_ link: URL) -> Bool
}
