@testable import AgentKit
import Core
import Foundation
import Testing

/// Codex's own home for the app, made in a temporary folder with a stand-in for the login file.
@Suite struct CodexHomeTests {
    final class Place {
        let root = FileManager.default.temporaryDirectory.appending(path: "codex-home-\(UUID().uuidString)")
        var home: CodexHome { CodexHome(folder: root.appending(path: "ours/Codex")) }
        var keyHome: CodexHome { CodexHome(folder: root.appending(path: "ours/Key"), access: .apiKey) }

        /// What `codex login` does for a home.
        func signIn(_ home: CodexHome, saying text: String = "stand-in for a login") throws {
            try FileManager.default.createDirectory(at: home.folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: home.folder.appending(path: "auth.json"))
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private func settings(_ home: CodexHome) throws -> String {
        try String(contentsOf: home.folder.appending(path: "config.toml"), encoding: .utf8)
    }

    /// Earlier versions made a link to the user's own login file. It goes, and what it led to stays.
    @Test func aLinkToTheUsersOwnLoginIsRemovedAndTheLoginIsLeftAlone() throws {
        let place = try Place()
        let theirs = place.root.appending(path: "theirs.json"), link = place.home.folder.appending(path: "auth.json")
        try FileManager.default.createDirectory(at: place.home.folder, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: theirs)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: theirs)
        #expect(!place.home.isSignedIn)
        try place.home.prepare()
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.home.folder.path) == ["config.toml"])
        #expect(try String(contentsOf: theirs, encoding: .utf8) == "theirs")
    }

    @Test func aSignInMadeForThisHomeIsKept() throws {
        let place = try Place()
        try place.signIn(place.home)
        try place.home.prepareToStart()
        #expect(place.home.isSignedIn)
        #expect(try String(contentsOf: place.home.folder.appending(path: "auth.json"), encoding: .utf8) == "stand-in for a login")
    }

    /// The folder is there all the same, because `codex login` needs it to be.
    @Test func withoutASignInCodexIsNotStartedAndTheMessageSaysWhereToLook() throws {
        let place = try Place()
        #expect(throws: AgentFailure(message: "Codex is not signed in for 3-DPO. Open Settings and choose Agents to see how to sign in, then try again.", sessionEnded: true)) {
            try place.home.prepareToStart()
        }
        #expect(FileManager.default.fileExists(atPath: place.home.folder.path))
        #expect(AgentKind.codex.signInCommand.contains(AgentKind.codexHome) && AgentKind.codex.signInCommand.hasSuffix("codex login"))
    }

    @Test func withAnApiKeyCodexKeepsItInMemoryAndNoLoginIsLeft() throws {
        let place = try Place()
        #expect(try { try place.keyHome.prepareToStart(); return try settings(place.keyHome) }().contains("\ncli_auth_credentials_store = \"ephemeral\"\n"))
        #expect(try { try place.home.prepare(); return try settings(place.home) }().contains("credentials_store") == false)
        try place.signIn(place.keyHome)
        place.keyHome.removeLogin()
        #expect(!place.keyHome.isSignedIn)
        try place.signIn(place.home)
        place.home.removeLogin()
        #expect(place.home.isSignedIn, "a sign-in is the user's and stays")
    }

    @Test func theSettingsSwitchOffWhatComesFromTheAccount() throws {
        let place = try Place()
        for home in [place.home, place.keyHome] {
            try home.prepare()
            let settings = try settings(home)
            #expect(settings == CodexHome.settings(for: home.access))
            #expect(settings.contains("web_search = \"disabled\""))
            for feature in ["apps", "plugins", "remote_plugin", "browser_use", "computer_use", "image_generation", "memories"] {
                #expect(settings.contains("\n\(feature) = false\n"), "\(feature) is not switched off")
            }
            #expect(!settings.contains("mcp_servers"), "the tool server is given when a thread starts, not here")
        }
    }

    @Test func settingsSomebodyEditedAreWrittenAgain() throws {
        let place = try Place()
        try place.home.prepare()
        try Data("web_search = \"live\"\n".utf8).write(to: place.home.folder.appending(path: "config.toml"))
        try place.home.prepare()
        #expect(try settings(place.home) == CodexHome.settings(for: .signIn))
    }

    @Test func whatCodexKeepsInTheFolderStays() throws {
        let place = try Place()
        try place.home.prepare()
        let thread = place.home.folder.appending(path: "sessions/thread.jsonl")
        try FileManager.default.createDirectory(at: thread.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a thread".utf8).write(to: thread)
        try place.home.prepare()
        #expect(FileManager.default.fileExists(atPath: thread.path))
    }

    @Test func theFolderIsTheUsersAlone() throws {
        let place = try Place()
        try place.home.prepare()
        let mode = try FileManager.default.attributesOfItem(atPath: place.home.folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
}
