import Core
import Foundation

extension LiveAgentLauncher.Configuration {
    /// Whether an agent has a login, told without starting it.
    ///
    /// Codex keeps its login in a file, and the app's own Codex home links to that file, so its
    /// being there is what a session needs; whether the login still works only Codex can find
    /// out. Claude Code keeps its login where only it should look, so nothing is known of it.
    public func signIn(of agent: AgentKind) -> AgentSignIn {
        switch agent {
        case .claude: .unknown
        case .codex: FileManager.default.fileExists(atPath: codexLogin.path) ? .signedIn : .notSignedIn
        }
    }
}
