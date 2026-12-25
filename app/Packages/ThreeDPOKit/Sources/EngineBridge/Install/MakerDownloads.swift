import Core
import Foundation

/// Who signed a program: Apple's identifier for the maker's team, and the maker's for the program.
/// A name can be anybody's; a team identifier is given out by Apple.
public struct SigningIdentity: Hashable, Sendable {
    public var maker: String
    public var team: String
    public var identifier: String
}

/// Where each program comes from. Every address, command and team identifier here is written up in
/// docs/release.md, with the maker's page it was taken from and the date. Read them there again
/// before a release.
struct MakerDownload: Sendable {
    enum Source: Sendable {
        /// The newest release the maker published on GitHub: `release` answers what it is, and the
        /// file is the one disk image under `files`.
        case gitHubRelease(release: URL, files: String)
        /// The maker's own installer, a script run as the person with `shell` and `variables`.
        case installer(URL, shell: String, variables: [String: String])
    }

    var source: Source
    var identity: SigningIdentity
    /// The app's name in the Applications folder, or the command's in `~/.local/bin`.
    var name: String
    /// The hosts it may come from. The first address leads on to the others.
    var hosts: Set<String>

    static func of(_ tool: ExternalTool) -> MakerDownload? {
        func address(_ text: String) -> URL { URL(string: text)! }
        guard let maker = tool.maker else { return nil }
        switch tool {
        // Bambu Lab gives no lasting address for Bambu Connect, so the person gets it from its page.
        case .python, .bambuConnect: return nil
        case .bambuStudio:
            return MakerDownload(
                source: .gitHubRelease(
                    release: address("https://api.github.com/repos/bambulab/BambuStudio/releases/latest"),
                    files: "https://github.com/bambulab/BambuStudio/releases/download/"),
                identity: .init(maker: maker, team: "T3UBR9Y3B2", identifier: "com.bambulab.bambu-studio"), name: "BambuStudio.app",
                hosts: ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"])
        case .claude:
            return MakerDownload(
                source: .installer(address("https://claude.ai/install.sh"), shell: "/bin/bash", variables: [:]),
                identity: .init(maker: maker, team: "Q6L2SF6YDW", identifier: "com.anthropic.claude-code"), name: "claude",
                hosts: ["claude.ai", "downloads.claude.ai"])
        case .codex:
            return MakerDownload(
                source: .installer(address("https://chatgpt.com/codex/install.sh"), shell: "/bin/sh", variables: ["CODEX_NON_INTERACTIVE": "1"]),
                identity: .init(maker: maker, team: "2DC432GLL2", identifier: "codex"), name: "codex",
                hosts: ["chatgpt.com", "releases.openai.com"])
        }
    }
}
