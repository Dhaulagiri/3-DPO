import Core
import Foundation

/// Codex's home folder for the app: one of its own, so that none of the user's Codex servers,
/// plugins, skills, hooks or memories reach a design session.
///
/// `CODEX_HOME` is how Codex documents being given another home, and each home has its own
/// sign-in, which the user makes with `codex login` (`AgentKind.signInCommand`). The app never
/// reads that file, nor puts one there. Codex keeps its threads here too, which is what lets a
/// conversation be picked up after the app restarts, so the folder is one that lasts.
///
/// A session with an API key has a home apart from that one, so that it cannot touch the sign-in.
struct CodexHome: Sendable, Equatable {
    enum Access: Sendable { case signIn, apiKey }

    var folder: URL
    var access = Access.signIn

    /// Where Codex keeps the sign-in in any of its homes.
    static let loginName = "auth.json"
    private var login: URL { folder.appending(path: Self.loginName) }

    /// Written afresh every time, so that nothing edited in can widen what a session may do.
    static func settings(for access: Access) -> String {
        """
        # A Codex home of 3-DPO's own: none of your servers, plugins, skills or hooks load from here.
        # 3-DPO writes this file each time it starts Codex, so changes made here are not kept.
        # These switches turn off what comes from the ChatGPT account instead of from a config file.
        web_search = "disabled"
        \(access == .apiKey ? "# Codex keeps the API key 3-DPO hands it in memory, and in no file.\ncli_auth_credentials_store = \"ephemeral\"\n" : "")
        [features]
        apps = false
        plugins = false
        remote_plugin = false
        browser_use = false
        computer_use = false
        image_generation = false
        memories = false

        """
    }

    /// Whether the user has signed in to Codex for this home. A link is not a sign-in made here:
    /// earlier versions of the app put one to the user's own login file.
    var isSignedIn: Bool {
        (try? FileManager.default.attributesOfItem(atPath: login.path))?[.type] as? FileAttributeType == .typeRegular
    }

    /// Makes the folder ready for Codex to start, or for the user to sign in.
    func prepare() throws(AgentFailure) {
        let files = FileManager.default
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if (try? files.destinationOfSymbolicLink(atPath: login.path)) != nil { try files.removeItem(at: login) }
            if access == .apiKey { removeLogin() }
            try Data(Self.settings(for: access).utf8).write(to: folder.appending(path: "config.toml"), options: .atomic)
        } catch {
            throw AgentFailure(message: "Codex’s folder could not be prepared: \(error.localizedDescription)", sessionEnded: true)
        }
    }

    func prepareToStart() throws(AgentFailure) {
        try prepare()
        guard access == .apiKey || isSignedIn else {
            throw AgentFailure(message: "Codex is not signed in for 3-DPO. Open Settings and choose Agents to see how to sign in, then try again.", sessionEnded: true)
        }
    }

    /// A Mac that is managed can be set to have Codex keep every login in a file. Nothing of an
    /// API key is left behind there either. Does nothing to a sign-in.
    func removeLogin() {
        if access == .apiKey { try? FileManager.default.removeItem(at: login) }
    }
}
