@testable import AgentKit
import Core
import Foundation
import Testing

/// Codex's own home for the app, made in a temporary folder with a stand-in for the login file.
@Suite struct CodexHomeTests {
    /// A temporary folder with a file standing in for the user's login, removed afterwards.
    final class Place {
        let root = FileManager.default.temporaryDirectory.appending(path: "codex-home-\(UUID().uuidString)")
        var login: URL { root.appending(path: "theirs/auth.json") }
        var home: CodexHome { CodexHome(folder: root.appending(path: "ours/Codex"), login: login) }
        var link: String { home.folder.appending(path: "auth.json").path }

        init(signedIn: Bool = true) throws {
            try FileManager.default.createDirectory(at: login.deletingLastPathComponent(), withIntermediateDirectories: true)
            if signedIn { try Data("stand-in for a login".utf8).write(to: login) }
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @Test func theLoginIsALinkAndNotACopy() throws {
        let place = try Place()
        try place.home.prepare()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link) == place.login.path)
        #expect(try FileManager.default.attributesOfItem(atPath: place.link)[.type] as? FileAttributeType == .typeSymbolicLink)
        // what Codex reads through it is the user's own file, as it is now
        try Data("signed in again".utf8).write(to: place.login)
        #expect(try String(contentsOfFile: place.link, encoding: .utf8) == "signed in again")
        // and nothing else in the folder holds it
        let names = try FileManager.default.contentsOfDirectory(atPath: place.home.folder.path).sorted()
        #expect(names == ["auth.json", "config.toml"])
    }

    @Test func theSettingsSwitchOffWhatComesFromTheAccount() throws {
        let place = try Place()
        try place.home.prepare()
        let settings = try String(contentsOf: place.home.folder.appending(path: "config.toml"), encoding: .utf8)
        #expect(settings == CodexHome.settings)
        #expect(settings.contains("web_search = \"disabled\""))
        for feature in ["apps", "plugins", "remote_plugin", "browser_use", "computer_use", "image_generation", "memories"] {
            #expect(settings.contains("\n\(feature) = false\n"), "\(feature) is not switched off")
        }
        #expect(!settings.contains("mcp_servers"), "the tool server is given when a thread starts, not here")
    }

    @Test func settingsSomebodyEditedAreWrittenAgain() throws {
        let place = try Place()
        try place.home.prepare()
        let settings = place.home.folder.appending(path: "config.toml")
        try Data("web_search = \"live\"\n".utf8).write(to: settings)
        try place.home.prepare()
        #expect(try String(contentsOf: settings, encoding: .utf8) == CodexHome.settings)
    }

    @Test func whatCodexKeepsInTheFolderStays() throws {
        let place = try Place()
        try place.home.prepare()
        let thread = place.home.folder.appending(path: "sessions/thread.jsonl")
        try FileManager.default.createDirectory(at: thread.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("a thread".utf8).write(to: thread)
        try place.home.prepare()
        #expect(FileManager.default.fileExists(atPath: thread.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link) == place.login.path)
    }

    @Test func aLinkToSomewhereElseIsPointedBack() throws {
        let place = try Place()
        try FileManager.default.createDirectory(at: place.home.folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: place.link, withDestinationPath: "/nowhere/auth.json")
        try place.home.prepare()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: place.link) == place.login.path)
    }

    @Test func withoutALoginThereIsNoHomeAndAMessageSayingWhy() throws {
        let place = try Place(signedIn: false)
        #expect(throws: AgentFailure(message: "Codex is not signed in. Run “codex login” in Terminal, then try again.", sessionEnded: true)) {
            try place.home.prepare()
        }
        #expect(!FileManager.default.fileExists(atPath: place.home.folder.path))
    }

    @Test func theFolderIsTheUsersAlone() throws {
        let place = try Place()
        try place.home.prepare()
        let mode = try FileManager.default.attributesOfItem(atPath: place.home.folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
}
