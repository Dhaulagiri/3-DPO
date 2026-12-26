import Foundation

/// Everything a design's window can ask for. `Session` implements it; views call it and watch
/// `DesignState` for the result. No method returns a value or throws: an outcome, including a
/// failure, shows up in the state and the transcript.
@MainActor
public protocol DesignActions: AnyObject {
    // MARK: conversation

    /// Sends a prompt to the selected agent, with the current selection attached if there is one.
    /// A prompt with a pin that is not on the current part is not sent, and the conversation says so.
    func send(_ prompt: Prompt)
    /// Stops the running turn.
    func stop()
    func answer(permission id: String, with answer: PermissionAnswer)
    /// Chooses the agent the next prompt goes to. A different agent starts a new conversation.
    func selectAgent(_ agent: AgentKind)
    /// Chooses the model the agent works with in this design, from the next prompt on and in the
    /// same conversation. `nil` is the agent's default.
    func selectModel(_ model: String?)

    // MARK: the part

    /// Opens one of `DesignState.starters` in a design that has no part, as its first iteration.
    func openStarter(_ id: StarterDesign.ID)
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
    func setKept(_ kept: Bool, for iteration: Iteration.ID)

    // MARK: model files

    /// Brings a model file the user chose or dropped into the design as an imported iteration.
    func importModel(from file: URL)
    /// Records the model's page link the user pasted, or clears it with `nil`.
    func setSourcePageLink(_ link: String?)
    /// Measures an imported model, which sets `DesignState.measurement`, or changes it, which
    /// makes one iteration. Sizes are in millimetres. Ignored while `parametersLocked` is true.
    /// Scaling works for any design; why one was not scaled is in `DesignState.resizeProblem`.
    func changeModel(_ operation: MeshOperation)
    /// Chooses whose settings an imported project is sliced with, and slices it.
    func chooseProjectSettings(_ settings: ProjectSettings)
    /// Makes the part the objects on another plate of the imported project, as one iteration, and
    /// slices it. Ignored while `parametersLocked` is true.
    func choosePlate(_ plate: Int)

    // MARK: printing

    /// Chooses what holds up the design's overhangs, and builds and slices it again. Saved with
    /// the design; not an iteration or an undo step. Ignored during a turn, and while an imported
    /// project is printed with its designer's settings.
    func setSupports(_ supports: Supports)
    /// Chooses the print quality, and builds and slices the design again. Saved with the design; one undo
    /// step and not an iteration. Ignored while `parametersLocked` is true, for a quality the printer
    /// does not have, and while an imported project is printed with its designer's settings.
    func setQuality(_ quality: PrintQuality)
    /// Chooses the colour and the filament of one body of a design in several colours, by its label,
    /// and builds and slices it again. An empty choice leaves both to the design. Saved with the
    /// design; one undo step and not an iteration. Ignored while `parametersLocked` is true.
    func setBody(_ label: String, to choice: BodyChoice)
    /// Chooses the colour of a design in one filament, `#RRGGBB`, or leaves it to the filament with
    /// `nil`, and slices it again. Saved with the design; one undo step and not an iteration. Ignored
    /// while `parametersLocked` is true.
    func setPartColour(_ colour: String?)
    /// Chooses the colour and the filament of one filament slot of an imported project printed with
    /// its designer's settings, and slices it again. An empty choice leaves both to the designer.
    /// Saved with the design; one undo step and not an iteration. Ignored while `parametersLocked`
    /// is true, and while the project is printed with 3-DPO's own settings.
    func setProjectSlot(_ slot: Int, to choice: BodyChoice)
    /// Chooses how many of the design are printed at once, from 1 to `CopyPlacement.most`, and slices
    /// them. The design stays one object. Saved with the design; one undo step and not an iteration.
    /// More than one of an imported project is printed with 3-DPO's own settings. Ignored while
    /// `parametersLocked` is true.
    func setCopies(_ count: Int)
    /// Prints one more of the design than now, for a copy that was pasted. As `setCopies` otherwise.
    func pasteCopy()
    /// Adds another saved design to this one's print, from its document. What is needed to print it
    /// is kept in this document; its conversation and history are not. Everything is printed with
    /// this design's printer, plate, print quality and supports, and the added design keeps its own
    /// colors. Saved with the design; one undo step and not an iteration. If it cannot be added,
    /// `DesignState.addProblem` says why. Ignored while `canPrintWith` is false.
    func printWith(_ document: URL)
    /// Chooses how many of an added design are printed. One undo step. Ignored while `parametersLocked` is true.
    func setCount(_ count: Int, ofAdded id: AddedDesign.ID)
    /// Takes an added design off this one's print. One undo step. Ignored while `parametersLocked` is true.
    func removeFromPrint(_ id: AddedDesign.ID)
    /// Takes an added design again from its own document, which has changed since. One undo step.
    /// Ignored unless `DesignState.changedOriginals` has it.
    func updateAdded(_ id: AddedDesign.ID)
    /// Splits the object into pieces that fit the printer and go back together with pegs, changes where
    /// it is cut, or prints it in one piece again. The design stays one object. Each bed of the pieces is
    /// sliced into a print file of its own, `DesignState.bedPrints`. Saved with the design; one undo step
    /// and not an iteration. What could not be done is in `DesignState.splitProblem`. Ignored while
    /// `DesignState.canSplit` is false.
    func changeSplit(_ change: SplitChange)
    /// Reads the layers of one bed's print file, as `readLayers` does.
    func readLayers(ofBed bed: Int)
    /// Reads the layers of the print file into `DesignState.layers`, unless they are there or on their
    /// way. Does nothing while there is no print file.
    func readLayers()
    /// Makes a small print that tries the design's clearance `DesignState.fitTestParameter` at five
    /// steps, and slices it, beside the design and without an agent. The result is in
    /// `DesignState.fitTest`; no iteration and no undo step. Ignored while `parametersLocked` is true,
    /// and until an agent has written the design's `fit_test.py`.
    /// - Parameter around: The clearance in the middle, in millimetres. `nil` is the design's own.
    func makeFitTest(around: Double?)
}

/// What the prompt field sends.
public struct Prompt: Hashable, Sendable {
    public var text: String
    /// Files the user attached or dropped onto the field.
    public var attachments: [URL]
    /// Plan mode: the agent proposes what it would do and changes nothing until told to go on.
    public var planFirst: Bool
    /// Notes at spots on the part on screen.
    public var pins: PinList
    /// A picture of the part with those pins on it, numbered, as PNG data. The agent is given it
    /// beside the pins. `nil` if there is none.
    public var pinPicture: Data?

    public init(_ text: String, attachments: [URL] = [], planFirst: Bool = false, pins: PinList = PinList(), pinPicture: Data? = nil) {
        self.text = text
        self.attachments = attachments
        self.planFirst = planFirst
        self.pins = pins
        self.pinPicture = pinPicture
    }

    /// What is asked, in words: the text, or a sentence that points at the pins if the user wrote
    /// only notes. `nil` if nothing is asked, and then there is nothing to send.
    public var request: String? {
        let written = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !written.isEmpty { return written }
        guard pins.contains(where: { !$0.line.isEmpty }) else { return nil }
        return pins.count == 1 ? "Make the change noted at the pin." : "Make the changes noted at the pins."
    }
}

/// A prompt with pins that never reached the agent. The window puts it back in the prompt field, so
/// that the pins and their notes do not have to be made again.
public struct ReturnedPrompt: Hashable, Sendable, Identifiable {
    public let id: UUID
    public var prompt: Prompt

    public init(id: UUID = UUID(), _ prompt: Prompt) {
        self.id = id
        self.prompt = prompt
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
