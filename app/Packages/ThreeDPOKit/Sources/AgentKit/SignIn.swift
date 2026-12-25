import Core
import Foundation

extension LiveAgentLauncher.Configuration {
    /// Whether an agent has a sign-in to use, told without starting it or opening any file.
    ///
    /// Codex keeps its sign-in in its home folder, and the app's Codex has a home of its own, so a
    /// file being there says that the user has signed in for it; whether it still works only Codex
    /// can find out. Claude Code keeps its sign-in where only it should look, so nothing is known.
    public func signIn(of agent: AgentKind) -> AgentSignIn {
        switch agent {
        case .claude: .unknown
        case .codex: CodexHome(folder: codexHome).isSignedIn ? .signedIn : .notSignedIn
        }
    }

    /// Makes the folder that the user signs in to Codex for, which has to be there before they do.
    public func prepareForSignIn() throws { try CodexHome(folder: codexHome).prepare() }
}
