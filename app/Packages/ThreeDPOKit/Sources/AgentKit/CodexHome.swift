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
    /// The Codex that is about to be started. Its commands have to be able to read it; see `limits`.
    var program: URL?

    /// The name of the limits a design's commands run under, which Codex says back when a
    /// conversation starts. `CodexWire` starts none under any other.
    static let limits = "design"

    /// Where Codex keeps the sign-in in any of its homes.
    static let loginName = "auth.json"
    private var login: URL { folder.appending(path: Self.loginName) }

    /// Written afresh every time, so that nothing edited in can widen what a session may do.
    ///
    /// The limits are a permission profile of Codex's, which macOS enforces on every command Codex
    /// runs and on Codex's own reading and writing of files. Without them a command could read the
    /// whole disk, and write to the Mac's temporary folder, where the app keeps the files that say
    /// which helper an agent starts and each window's line to its tools. A command that needs more
    /// is asked about on a card. Tried against codex-cli 0.180.0, whose `thread/start` answers
    /// with the profile it took.
    static func settings(for access: Access, program: URL? = nil) -> String {
        """
        # A Codex home of 3-DPO's own: none of your servers, plugins, skills or hooks load from here.
        # 3-DPO writes this file each time it starts Codex, so changes made here are not kept.
        # These switches turn off what comes from the ChatGPT account instead of from a config file.
        web_search = "disabled"
        \(access == .apiKey ? "# Codex keeps the API key 3-DPO hands it in memory, and in no file.\ncli_auth_credentials_store = \"ephemeral\"\n" : "")
        # What a command that Codex runs may touch without asking you; see below.
        default_permissions = "\(limits)"

        [features]
        apps = false
        plugins = false
        remote_plugin = false
        browser_use = false
        computer_use = false
        image_generation = false
        memories = false

        # A command reads and changes the design's folder, which is the one Codex is started in, and
        # a folder of its own for temporary files. It reads what macOS needs to run a program. The
        # rest of the disk is closed to it, your home folder and the Mac's own temporary folders
        # included, and so is the internet.
        [permissions.\(limits)]
        description = "One design's folder, and nothing else of yours."
        extends = ":workspace"

        [permissions.\(limits).filesystem]
        ":root" = "deny"
        ":minimal" = "read"
        ":tmpdir" = "write"
        ":slash_tmp" = "deny"
        \(readable(for: program).map { "\(quoted($0)) = \"read\"\n" }.joined())
        [permissions.\(limits).network]
        enabled = false

        """
    }

    /// The folders Codex itself is in. It runs each command through a second copy of itself, started
    /// by the path the first was started by, and inside the limits that copy has to be readable.
    static func readable(for program: URL?) -> [String] {
        guard let program else { return [] }
        let real = program.resolvingSymlinksInPath()
        var folders = [program.deletingLastPathComponent().path, real.deletingLastPathComponent().path]
        // Installed with npm, what `codex` names is a script that starts the real program from
        // elsewhere in its package. Not tried: the installer the app uses puts one program there.
        if let packages = real.pathComponents.lastIndex(of: "node_modules") {
            folders.append(NSString.path(withComponents: Array(real.pathComponents[...packages])))
        }
        var seen: Set<String> = []
        return folders.filter { $0.hasPrefix("/") && $0 != "/" && seen.insert($0).inserted }
    }

    /// A text as TOML writes one between quotation marks.
    private static func quoted(_ text: String) -> String {
        "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\""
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
            try Data(Self.settings(for: access, program: program).utf8).write(to: folder.appending(path: "config.toml"), options: .atomic)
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
