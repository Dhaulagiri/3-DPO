import Core
import Foundation

/// Codex's home folder for the app: one of its own, so that none of the user's Codex servers,
/// plugins, skills, hooks or memories reach a design session.
///
/// It holds a link to the user's existing login, never a copy of it, and the settings that switch
/// off what would otherwise come from the user's account. Codex keeps its threads here, which is
/// what lets a conversation be picked up after the app restarts, so the folder is one that lasts.
struct CodexHome: Sendable, Equatable {
    var folder: URL
    /// The user's own login file, `auth.json` in their Codex home.
    var login: URL

    /// The name of the login file in any Codex home.
    static let loginName = "auth.json"

    /// Written afresh every time, so that nothing edited in can widen what a session may do.
    static let settings = """
        # A Codex home of 3-DPO's own: none of your servers, plugins, skills or hooks load from here.
        # 3-DPO writes this file each time it starts Codex, so changes made here are not kept.
        # These switches turn off what comes from the ChatGPT account instead of from a config file.
        web_search = "disabled"

        [features]
        apps = false
        plugins = false
        remote_plugin = false
        browser_use = false
        computer_use = false
        image_generation = false
        memories = false

        """

    /// Makes the folder ready for Codex to start in. Fails if the user has not signed in to Codex.
    func prepare() throws(AgentFailure) {
        let files = FileManager.default
        guard files.fileExists(atPath: login.path) else {
            throw AgentFailure(message: "Codex is not signed in. Run “codex login” in Terminal, then try again.", sessionEnded: true)
        }
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let link = folder.appending(path: Self.loginName).path
            if let destination = try? files.destinationOfSymbolicLink(atPath: link) {
                if destination != login.path {
                    try files.removeItem(atPath: link)
                    try files.createSymbolicLink(atPath: link, withDestinationPath: login.path)
                }
            } else if !files.fileExists(atPath: link) {
                try files.createSymbolicLink(atPath: link, withDestinationPath: login.path)
            }
            // Anything else there is a file only Codex can have written, and it is Codex's to keep.
            try Data(Self.settings.utf8).write(to: folder.appending(path: "config.toml"), options: .atomic)
        } catch {
            throw AgentFailure(message: "Codex’s folder could not be prepared: \(error.localizedDescription)", sessionEnded: true)
        }
    }
}
