import AgentKit
import Foundation
import TestSupport
import Testing

@Suite struct SignInTests {
    @Test func codexIsSignedInWhenItHasALoginForTheAppsHome() throws {
        let home = try Fixtures.temporaryFolder("codex-login")
        defer { try? FileManager.default.removeItem(at: home) }
        var configuration = LiveAgentLauncher.Configuration(claude: nil, codex: nil, environment: [:])
        configuration.codexHome = home
        #expect(configuration.signIn(of: .codex) == .notSignedIn)
        try Data("{}".utf8).write(to: home.appending(component: "auth.json"))
        #expect(configuration.signIn(of: .codex) == .signedIn)
        #expect(configuration.signIn(of: .claude) == .unknown)
    }
}
