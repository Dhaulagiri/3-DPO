import Core
import Foundation

/// The link opener every test uses. It opens nothing and remembers what it was asked to open,
/// so a test can check the Bambu Connect link without Bambu Connect ever hearing of it.
@MainActor
public final class FakeLinkOpener: LinkOpener {
    public private(set) var opened: [URL] = []
    /// What `open` returns: set it to false to play "nothing could open the link".
    public var succeeds = true

    public init() {}

    @discardableResult
    public func open(_ link: URL) -> Bool {
        opened.append(link)
        return succeeds
    }
}

/// A `DesignActions` that does nothing but remember what was asked, for testing views.
@MainActor
public final class RecordingDesignActions: DesignActions {
    public enum Call: Equatable {
        case send(Prompt)
        case stop
        case answer(permission: String, PermissionAnswer)
        case selectAgent(AgentKind)
        case selectModel(String?)
        case openStarter(StarterDesign.ID)
        case setParameter(String, ParameterValue)
        case selectFace(FacePick?)
        case goBack
        case restore(Iteration.ID)
        case preview(Iteration.ID?)
        case setKept(Bool, Iteration.ID)
        case importModel(URL)
        case setSourcePageLink(String?)
        case changeModel(MeshOperation)
        case chooseProjectSettings(ProjectSettings)
        case choosePlate(Int)
        case setSupports(Supports)
        case setQuality(PrintQuality)
        case setBody(String, BodyChoice)
        case setPartColour(String?)
        case setProjectSlot(Int, BodyChoice)
        case setCopies(Int)
        case printWith(URL)
        case setCount(Int, AddedDesign.ID)
        case removeFromPrint(AddedDesign.ID)
        case updateAdded(AddedDesign.ID)
        case pasteCopy
        case readLayers
        case readBedLayers(Int)
        case changeSplit(SplitChange)
        case makeFitTest(around: Double?)
    }

    public private(set) var calls: [Call] = []

    public init() {}

    public func send(_ prompt: Prompt) { calls.append(.send(prompt)) }
    public func stop() { calls.append(.stop) }
    public func answer(permission id: String, with answer: PermissionAnswer) { calls.append(.answer(permission: id, answer)) }
    public func selectAgent(_ agent: AgentKind) { calls.append(.selectAgent(agent)) }
    public func selectModel(_ model: String?) { calls.append(.selectModel(model)) }
    public func openStarter(_ id: StarterDesign.ID) { calls.append(.openStarter(id)) }
    public func setParameter(_ name: String, to value: ParameterValue) { calls.append(.setParameter(name, value)) }
    public func selectFace(_ pick: FacePick?) { calls.append(.selectFace(pick)) }
    public func goBack() { calls.append(.goBack) }
    public func restore(_ iteration: Iteration.ID) { calls.append(.restore(iteration)) }
    public func preview(_ iteration: Iteration.ID?) { calls.append(.preview(iteration)) }
    public func setKept(_ kept: Bool, for iteration: Iteration.ID) { calls.append(.setKept(kept, iteration)) }
    public func importModel(from file: URL) { calls.append(.importModel(file)) }
    public func setSourcePageLink(_ link: String?) { calls.append(.setSourcePageLink(link)) }
    public func changeModel(_ operation: MeshOperation) { calls.append(.changeModel(operation)) }
    public func chooseProjectSettings(_ settings: ProjectSettings) { calls.append(.chooseProjectSettings(settings)) }
    public func choosePlate(_ plate: Int) { calls.append(.choosePlate(plate)) }
    public func setQuality(_ quality: PrintQuality) { calls.append(.setQuality(quality)) }
    public func setSupports(_ supports: Supports) { calls.append(.setSupports(supports)) }
    public func setBody(_ label: String, to choice: BodyChoice) { calls.append(.setBody(label, choice)) }
    public func setPartColour(_ colour: String?) { calls.append(.setPartColour(colour)) }
    public func setProjectSlot(_ slot: Int, to choice: BodyChoice) { calls.append(.setProjectSlot(slot, choice)) }
    public func setCopies(_ count: Int) { calls.append(.setCopies(count)) }
    public func printWith(_ document: URL) { calls.append(.printWith(document)) }
    public func setCount(_ count: Int, ofAdded id: AddedDesign.ID) { calls.append(.setCount(count, id)) }
    public func removeFromPrint(_ id: AddedDesign.ID) { calls.append(.removeFromPrint(id)) }
    public func updateAdded(_ id: AddedDesign.ID) { calls.append(.updateAdded(id)) }
    public func pasteCopy() { calls.append(.pasteCopy) }
    public func changeSplit(_ change: SplitChange) { calls.append(.changeSplit(change)) }
    public func readLayers(ofBed bed: Int) { calls.append(.readBedLayers(bed)) }
    public func readLayers() { calls.append(.readLayers) }
    public func makeFitTest(around: Double?) { calls.append(.makeFitTest(around: around)) }
}

/// Finds the recordings and other files under `Sources/TestSupport/Fixtures`.
public enum Fixtures {
    /// The fixtures folder as it sits in the built test bundle.
    public static var folder: URL { Bundle.module.resourceURL!.appending(component: "Fixtures") }

    /// A scripted session by its folder name under `Fixtures/sessions`.
    public static func scriptedSession(_ name: String) throws -> ScriptedSession {
        try ScriptedSession(folder: folder.appending(components: "sessions", name))
    }

    /// A raw agent stream, one line of the agent's own output per element, from
    /// `Fixtures/raw/<agent>/<name>.jsonl`. Only the adapter tests in AgentKit read these.
    public static func rawStream(_ agent: AgentKind, _ name: String) throws -> [String] {
        let file = folder.appending(components: "raw", agent.rawValue, "\(name).jsonl")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// A new, empty folder for one test, outside the repository. The caller removes it.
    public static func temporaryFolder(_ label: String = "test") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(component: "3dpo-\(label)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
