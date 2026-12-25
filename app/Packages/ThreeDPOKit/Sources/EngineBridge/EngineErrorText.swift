import Core
import Foundation

/// What to tell the user or the agent. A missing program says what to do about it.
extension EngineError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .workerStopped(let detail):
            detail.isEmpty ? "The geometry engine stopped." : "The geometry engine stopped. \(detail)"
        case .requestFailed(let message): message
        case .invalidReply(let problem): "The geometry engine gave an answer the app does not understand: \(problem)"
        case .sliceFailed(let message): message
        case .missing(let tool, let lookedIn):
            "\(tool.displayName.prefix(1).uppercased() + tool.displayName.dropFirst()) was not found. Looked in \(lookedIn). \(tool.advice())"
        }
    }
}

extension ExternalTool {
    /// What to do when the program is not there.
    func advice(isDevelopmentBuild: Bool = EngineConfiguration.isDevelopmentBuild) -> String {
        typealias Variable = EngineConfiguration.Variable
        return switch self {
        case .bambuStudio: "Install Bambu Studio in Applications, or set \(Variable.bambuStudio) to where it is."
        case .bambuConnect: "Install Bambu Connect in Applications, or set \(Variable.bambuConnect) to where it is."
        case .python where !isDevelopmentBuild:
            "It is part of 3-DPO, so this copy of the app is incomplete. Download 3-DPO again and put it in Applications in place of this one."
        case .python: "Run `uv sync` in the 3-DPO toolkit's folder, and set \(Variable.root) to that folder if the app is elsewhere."
        case .claude: "Install Claude Code, or set \(Variable.claude) to where it is."
        case .codex: "Install Codex, or set \(Variable.codex) to where it is."
        }
    }
}
