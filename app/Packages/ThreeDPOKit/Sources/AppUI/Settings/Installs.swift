import Core
import Foundation
import Observation

/// Installing what is missing, as the setup window and Settings both show it: what is being
/// asked, how far it is, and how it went. Nothing is fetched until the person asks for a program,
/// and nothing is installed until they have agreed to that one.
@MainActor @Observable
public final class Installs {
    enum State: Equatable {
        case idle
        /// Finding out what would be fetched.
        case looking
        case asking(InstallOffer)
        case working(InstallStep)
        /// Installed since the app was opened.
        case installed
        case failed(String)
    }

    private var states: [ExternalTool: State] = [:]
    @ObservationIgnored private var tasks: [ExternalTool: Task<Void, Never>] = [:]
    /// `nil` where nothing can be installed; the app then only shows the makers' pages.
    @ObservationIgnored private let installer: (any ToolInstaller)?
    /// Looks for the programs again, and says whether this one is now found.
    @ObservationIgnored var isFound: (ExternalTool) -> Bool = { _ in false }

    public init(_ installer: (any ToolInstaller)? = nil) { self.installer = installer }

    func canInstall(_ tool: ExternalTool) -> Bool { installer != nil && tool.source != nil }
    /// Something is being fetched or put in place.
    var isWorking: Bool { states.values.contains { if case .working = $0 { true } else { false } } }
    func state(_ tool: ExternalTool) -> State { states[tool] ?? .idle }

    /// Finds out what would be fetched, and asks.
    func ask(for tool: ExternalTool) {
        guard let installer, canInstall(tool), tasks[tool] == nil else { return }
        run(tool, showing: .looking) { [weak self] in
            let offer = try await installer.offer(for: tool)
            self?.states[tool] = .asking(offer)
        }
    }

    /// Does what the person has just agreed to.
    func agree(to offer: InstallOffer) {
        guard let installer, state(offer.tool) == .asking(offer), tasks[offer.tool] == nil else { return }
        let tool = offer.tool
        run(tool, showing: .working(.downloading(received: 0, total: offer.bytes))) { [weak self] in
            try await installer.install(offer) { step in
                Task { @MainActor in self?.note(step, of: tool) }
            }
            guard let self else { return }
            guard isFound(tool) else { throw InstallProblem("\(tool.name) was installed, but 3-DPO does not find it. Choose Check Again.") }
            states[tool] = .installed
        }
    }

    /// Stops what is going on, or says no to what was asked.
    func cancel(_ tool: ExternalTool) {
        if let task = tasks[tool] { task.cancel() } else { states[tool] = nil }
    }

    /// Steps arrive in tasks of their own, so one can come when it is all over.
    private func note(_ step: InstallStep, of tool: ExternalTool) {
        guard case .working(let now) = state(tool), tasks[tool]?.isCancelled == false else { return }
        if case .downloading = step { guard case .downloading = now else { return } }
        states[tool] = .working(step)
    }

    private func run(_ tool: ExternalTool, showing state: State, _ work: @escaping @MainActor () async throws -> Void) {
        states[tool] = state
        tasks[tool] = Task { [weak self] in
            do { try await work() } catch {
                let stopped = error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
                self?.states[tool] = stopped ? nil : .failed(error.localizedDescription)
            }
            self?.tasks[tool] = nil
        }
    }

    /// For tests: waits until nothing is going on.
    func settle(_ tool: ExternalTool) async { await tasks[tool]?.value }

    /// For pictures of a moment that passes.
    func show(_ state: State, for tool: ExternalTool) { states[tool] = state }
}

extension Installs.State {
    var isUnderWay: Bool { switch self { case .looking, .asking, .working: true; case .idle, .installed, .failed: false } }
}

extension InstallStep {
    /// What is happening, in a few words.
    func words(for tool: ExternalTool) -> String {
        switch self {
        case .downloading(let received, let total?): "Downloading: \(Self.megabytes(received)) of \(Self.megabytes(total))"
        case .downloading(let received, nil): received == 0 ? "Downloading" : "Downloading: \(Self.megabytes(received))"
        case .checking: "Checking that it was signed by \(tool.maker ?? "its maker")"
        case .copying: "Copying it to the Applications folder"
        case .runningInstaller: "\(tool.maker ?? "The maker")’s installer is downloading and installing \(tool.name)"
        }
    }

    /// Between 0 and 1, where it is known.
    var fraction: Double? {
        guard case .downloading(let received, let total?) = self, total > 0 else { return nil }
        return min(1, Double(received) / Double(total))
    }

    /// In MB, whatever the size.
    static func megabytes(_ bytes: Int64) -> String {
        let megabytes = Double(bytes) / 1_000_000
        return "\(megabytes.formatted(.number.precision(.fractionLength(megabytes < 10 && bytes > 0 ? 1 : 0)))) MB"
    }
}
