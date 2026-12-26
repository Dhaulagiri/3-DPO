import Core
@testable import EngineBridge
import CryptoKit
import Foundation
import Synchronization
import TestSupport
import Testing

/// Installs of made-up programs into a temporary folder, from a stand-in for the network. Nothing
/// is downloaded, and nothing outside the test's own folder is touched.
@Suite(.timeLimit(.minutes(2))) struct ProgramInstallerTests {
    /// Folders in place of Applications and the home folder, removed afterwards.
    final class Mac: Sendable {
        let root: URL
        let unchecked: UncheckedPrograms
        var applications: URL { root.appending(component: "Applications") }
        var home: URL { root.appending(component: "home") }
        var scratch: URL { root.appending(component: "scratch") }

        init() throws {
            root = try Fixtures.temporaryFolder("installs").resolvingSymlinksInPath()
            unchecked = UncheckedPrograms(defaults: UserDefaults(suiteName: "io.github.dhaulagiri.3dpo.tests.\(UUID().uuidString)")!)
            for folder in [applications, home, scratch] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func installer(_ files: [String: Data], _ signatures: any SignatureChecking = StandInSignatures(), pace: Duration = .zero) -> (ProgramInstaller, StandInDownloader) {
            let downloader = StandInDownloader(files, pace: pace)
            return (ProgramInstaller(
                places: .init(applications: applications, home: home, scratch: scratch), downloader: downloader, signatures: signatures, unchecked: unchecked), downloader)
        }

        func contents(_ folder: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        var configuration: EngineConfiguration {
            EngineConfiguration(
                python: nil, bambuStudio: applications.appending(component: "BambuStudio.app"),
                bambuConnect: applications.appending(component: "Bambu Connect.app"), commandFolders: [home.appending(path: ".local/bin")])
        }
        func isFound(_ tool: ExternalTool) -> Bool { if case .found = configuration.status(of: tool) { true } else { false } }
    }

    private final class Steps: Sendable {
        let seen = Mutex<[InstallStep]>([])
        var report: @Sendable (InstallStep) -> Void { { step in self.seen.withLock { $0.append(step) } } }
        var kinds: [String] {
            seen.withLock { $0 }.map { "\($0)".prefix { $0 != "(" } }.map(String.init).reduce(into: []) { if $0.last != $1 { $0.append($1) } }
        }
    }

    private static let latest = "https://api.github.com/repos/bambulab/BambuStudio/releases/latest"
    private static let studio = "https://github.com/bambulab/BambuStudio/releases/download/v9/Bambu_Studio_v9.dmg"

    /// Making a disk image takes a second or more, so one of each does for every test.
    private static let studioImage = Result { try StandInPrograms.diskImage(app: "BambuStudio.app", identifier: "com.bambulab.bambu-studio") }

    private static func studioFiles(sum: String? = nil, address: String = studio) throws -> [String: Data] {
        let image = try studioImage.get()
        let real = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        return [latest: StandInPrograms.release(image: image, address: address, sha256: sum ?? real), address: image]
    }

    private func problem(_ work: () async throws -> Void) async -> String? {
        do { try await work() } catch { return error.localizedDescription }
        return nil
    }

    // MARK: apps

    @Test func anAppIsOfferedWithItsAddressAndSizeAndThenInstalled() async throws {
        let mac = try Mac(), files = try Self.studioFiles(), steps = Steps()
        let (installer, downloader) = mac.installer(files)
        let offer = try await installer.offer(for: .bambuStudio)
        #expect(offer.address.absoluteString == Self.studio)
        #expect(offer.bytes == Int64(files[Self.studio]!.count))
        #expect(offer.destination == "the Applications folder" && offer.command == nil)
        #expect(downloader.asked.map(\.absoluteString) == [Self.latest], "nothing but the list of releases is fetched before the person agrees")
        #expect(!mac.isFound(.bambuStudio) && mac.contents(mac.applications) == [])

        try await installer.install(offer, report: steps.report)
        #expect(mac.contents(mac.applications) == ["BambuStudio.app"])
        #expect(mac.isFound(.bambuStudio), "by the app's usual way of looking")
        #expect(steps.kinds == ["downloading", "checking", "copying"])
        #expect(mac.contents(mac.scratch) == [], "the download is gone")
    }

    /// The copy is checked as well, and both checks ask for Bambu Lab's own team.
    @Test func theRightMakerIsAskedForBeforeAndAfterTheCopy() async throws {
        let mac = try Mac(), asked = Asked()
        let (installer, _) = mac.installer(try Self.studioFiles(), StandInSignatures { item, identity in
            asked.list.withLock { $0.append("\(identity.team) \(identity.identifier) \(item.path.hasPrefix(mac.scratch.path) ? "download" : "copy")") }
            return nil
        })
        try await installer.install(try await installer.offer(for: .bambuStudio)) { _ in }
        #expect(asked.list.withLock { $0 } == ["T3UBR9Y3B2 com.bambulab.bambu-studio download", "T3UBR9Y3B2 com.bambulab.bambu-studio copy"])
    }
    private final class Asked: Sendable { let list = Mutex<[String]>([]) }

    /// With macOS's own check in place of the stand-in: a generated app has nobody's signature.
    @Test func anAppThatFailsItsCheckIsDeletedAndNeverCopied() async throws {
        let mac = try Mac(), steps = Steps()
        let (installer, _) = mac.installer(try Self.studioFiles(), MakerSignatures())
        let offer = try await installer.offer(for: .bambuStudio)
        #expect(await problem { try await installer.install(offer, report: steps.report) } == "What was downloaded is damaged or has been changed since it was signed. It has been deleted.")
        #expect(steps.kinds == ["downloading", "checking"])
        #expect(mac.contents(mac.applications) == [] && mac.contents(mac.scratch) == [])
    }

    @Test func aFileThatIsNotTheOnePublishedIsRefused() async throws {
        let mac = try Mac()
        let (installer, _) = mac.installer(try Self.studioFiles(sum: String(repeating: "0", count: 64)))
        let offer = try await installer.offer(for: .bambuStudio)
        #expect(await problem { try await installer.install(offer) { _ in } } == "What was downloaded is not the file Bambu Lab published.")
        #expect(mac.contents(mac.applications) == [] && mac.contents(mac.scratch) == [])
    }

    @Test func aReleaseThatPointsElsewhereIsNotOffered() async throws {
        let mac = try Mac()
        for address in ["https://example.com/Bambu_Studio.dmg", "https://github.com/bambulab/BambuStudio/releases/download/../../../other/x.dmg"] {
            let (installer, _) = mac.installer(try Self.studioFiles(address: address))
            #expect(await problem { _ = try await installer.offer(for: .bambuStudio) }?.contains("was not found among Bambu Lab’s releases") == true)
        }
        // Nor is an offer that was changed on the way.
        let (installer, downloader) = mac.installer([:])
        for tool in [ExternalTool.bambuStudio, .claude, .codex] {
            let offer = InstallOffer(tool: tool, address: URL(string: "https://example.com/x")!, destination: "")
            #expect(await problem { try await installer.install(offer) { _ in } }?.hasPrefix("The address is not one of") == true)
        }
        #expect(downloader.asked == [])
    }

    @Test func whatIsAlreadyThereIsLeftAlone() async throws {
        let mac = try Mac()
        let there = mac.applications.appending(component: "BambuStudio.app")
        try Data("mine".utf8).write(to: there)
        let (installer, downloader) = mac.installer([:])
        let said = await problem { _ = try await installer.offer(for: .bambuStudio) }
        #expect(said?.contains("does not replace") == true && downloader.asked == [])
        #expect(try String(contentsOf: there, encoding: .utf8) == "mine")
        try FileManager.default.removeItem(at: there)
        // One that appears between the offer and the end of the copy stays too.
        let (second, _) = mac.installer(try Self.studioFiles(), StandInSignatures { item, _ in
            if item.path.hasPrefix(mac.applications.path) { try? Data("mine".utf8).write(to: there) }
            return nil
        })
        let offer = try await second.offer(for: .bambuStudio)
        #expect(await problem { try await second.install(offer) { _ in } }?.contains("could not be put at") == true)
        #expect(try String(contentsOf: there, encoding: .utf8) == "mine")
        #expect(mac.contents(mac.applications) == ["BambuStudio.app"], "and no half-made copy")
    }

    @Test func aDownloadCanBeStopped() async throws {
        let mac = try Mac()
        let offer = try await mac.installer(try Self.studioFiles()).0.offer(for: .bambuStudio)
        let (installer, _) = mac.installer(try Self.studioFiles(), pace: .milliseconds(200))
        let install = Task { try await installer.install(offer) { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        install.cancel()
        await #expect(throws: CancellationError.self) { try await install.value }
        #expect(mac.contents(mac.applications) == [] && mac.contents(mac.scratch) == [])
    }

    @Test func bambuConnectIsNotDownloaded() async throws {
        let mac = try Mac()
        let (installer, downloader) = mac.installer([:])
        #expect(await problem { _ = try await installer.offer(for: .bambuConnect) } == "This is not something 3-DPO can install.")
        #expect(downloader.asked == [])
    }

    // MARK: the agents' own installers

    @Test(arguments: [(ExternalTool.claude, "/bin/bash install.sh"), (.codex, "CODEX_NON_INTERACTIVE=1 /bin/sh install.sh")])
    func anAgentIsInstalledByItsMakersInstallerAsThePerson(tool: ExternalTool, command: String) async throws {
        let mac = try Mac(), steps = Steps()
        let address = tool == .claude ? "https://claude.ai/install.sh" : "https://chatgpt.com/codex/install.sh"
        let (installer, downloader) = mac.installer([address: StandInPrograms.installer(of: tool.rawValue)])
        let offer = try await installer.offer(for: tool)
        #expect(offer.address.absoluteString == address && offer.command == command)
        #expect(downloader.asked == [], "nothing is fetched before the person agrees")
        try await installer.install(offer, report: steps.report)
        #expect(mac.isFound(tool))
        #expect(mac.unchecked.tools == [])
        #expect(steps.kinds == ["downloading", "checking", "runningInstaller", "checking"])
        #expect(mac.contents(mac.scratch) == [])
        // It gets a plain environment, not the app's, which can hold keys.
        let environment = try String(contentsOf: mac.home.appending(component: "installer-environment.txt"), encoding: .utf8)
        let names = Set(environment.split(separator: "\n").map { String($0.prefix { $0 != "=" }) })
        #expect(names.subtracting(["HOME", "USER", "LOGNAME", "SHELL", "PATH", "TMPDIR", "LANG", "CODEX_NON_INTERACTIVE", "PWD", "SHLVL", "_", "OLDPWD", "__CF_USER_TEXT_ENCODING"]) == [])
    }

    /// What the installer left is checked by macOS itself here, and is nobody's.
    @Test func anAgentThatFailsItsCheckIsRemovedAgain() async throws {
        let mac = try Mac()
        let (installer, _) = mac.installer(["https://claude.ai/install.sh": StandInPrograms.installer(of: "claude")], MakerSignatures())
        let offer = try await installer.offer(for: .claude)
        #expect(await problem { try await installer.install(offer) { _ in } } != nil)
        #expect(!mac.isFound(.claude) && mac.contents(mac.home.appending(path: ".local/bin")) == [])
        #expect(mac.contents(mac.home.appending(path: ".local/share/claude")) == [])
        #expect(mac.unchecked.tools == [])
    }

    @Test func aPageInPlaceOfAnInstallerIsNotRun() async throws {
        let mac = try Mac()
        let (installer, _) = mac.installer(["https://claude.ai/install.sh": Data("<html>Not here</html>".utf8)])
        let offer = try await installer.offer(for: .claude)
        #expect(await problem { try await installer.install(offer) { _ in } } == "What Anthropic sent is not its installer.")
        #expect(mac.contents(mac.home) == [])
    }

    @Test func anInstallerThatFailsSaysWhy() async throws {
        let mac = try Mac()
        let (installer, _) = mac.installer(["https://chatgpt.com/codex/install.sh": Data("#!/bin/sh\necho \"No room in $HOME\" >&2\nexit 3\n".utf8)])
        let offer = try await installer.offer(for: .codex)
        #expect(await problem { try await installer.install(offer) { _ in } } == "OpenAI’s installer stopped: No room in ~")
    }

    @Test func stoppingAnInstallerStopsWhatItStarted() async throws {
        let mac = try Mac()
        let script = "#!/bin/sh\nsleep 600 &\necho $! > \"$HOME/child.txt\"\nwait\n"
        let (installer, _) = mac.installer(["https://claude.ai/install.sh": Data(script.utf8)])
        let offer = try await installer.offer(for: .claude)
        let install = Task { try await installer.install(offer) { _ in } }
        let note = mac.home.appending(component: "child.txt")
        #expect(try await eventually { (try? String(contentsOf: note, encoding: .utf8))?.hasSuffix("\n") == true })
        install.cancel()
        await #expect(throws: CancellationError.self) { try await install.value }
        let child = try #require(pid_t(String(contentsOf: note, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(try await eventually { !isRunning(child) })
        #expect(mac.unchecked.tools == [])
    }

    /// The app was closed between the end of an installer and the check.
    @Test func aCheckThatWasCutShortIsMadeUpForLater() async throws {
        let mac = try Mac()
        let program = mac.home.appending(path: ".local/bin/claude")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: program)
        mac.unchecked.add(.claude)
        mac.unchecked.add(.codex)
        await mac.installer([:], MakerSignatures()).0.finishChecks()
        #expect(mac.unchecked.tools == [.claude], "it is nobody's and stays unused; there is no Codex to check")
        await mac.installer([:]).0.finishChecks()
        #expect(mac.unchecked.tools == [])
    }

    // MARK: who is asked for what

    @Test func everyDownloadIsSecureAndFromItsMaker() throws {
        for tool in ExternalTool.allCases where ![.python, .bambuConnect].contains(tool) {
            let download = try #require(MakerDownload.of(tool))
            let address = switch download.source {
            case .gitHubRelease(let release, _): release
            case .installer(let address, _, _): address
            }
            #expect(address.scheme == "https" && download.hosts.contains(address.host() ?? ""))
            #expect(download.identity.team.wholeMatch(of: /[A-Z0-9]{10}/) != nil)
            #expect(MakerSignatures.requirement(download.identity).contains("subject.OU] = \"\(download.identity.team)\""))
        }
        #expect(MakerDownload.of(.python) == nil)
    }

    /// A program that came with macOS is genuine, and is still not Anthropic's.
    @Test func aGenuineProgramOfSomebodyElseIsRefused() async throws {
        let said = await problem { try await MakerSignatures().check(URL(filePath: "/bin/ls"), is: MakerDownload.of(.claude)!.identity) }
        #expect(said == "What was downloaded is not signed by Anthropic. It has been deleted.")
    }
}
