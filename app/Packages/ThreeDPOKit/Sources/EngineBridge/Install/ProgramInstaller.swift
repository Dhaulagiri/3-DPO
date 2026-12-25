import Core
import CryptoKit
import Darwin
import Foundation

/// Installs the programs the app needs from their makers' own downloads.
///
/// What is fetched is untrusted until its signature has been checked, so it goes into a new, empty
/// folder of its own, and an app is not copied anywhere before the check. An agent's program is put
/// in place by its maker's installer, which is a script nobody can sign; so the script comes only
/// from the maker's own address, and the program it leaves is checked before the app will use it.
///
/// Nothing already on the Mac is replaced, moved or stopped.
public struct ProgramInstaller: ToolInstaller {
    public struct Places: Sendable {
        /// Where apps go: the folder the app looks for them in.
        public var applications: URL
        /// The person's home folder. The makers' installers put their programs under it.
        public var home: URL
        /// Where downloads are kept while they are looked at.
        public var scratch: URL

        public init(applications: URL, home: URL, scratch: URL = FileManager.default.temporaryDirectory) {
            self.applications = applications
            self.home = home
            self.scratch = scratch
        }
    }

    private let places: Places
    private let downloader: any FileDownloader
    private let signatures: any SignatureChecking
    public let unchecked: UncheckedPrograms

    private static let imageLimit: Int64 = 2_000_000_000
    private static let textLimit: Int64 = 2_000_000

    public init(places: Places, downloader: any FileDownloader, signatures: any SignatureChecking, unchecked: UncheckedPrograms) {
        self.places = places
        self.downloader = downloader
        self.signatures = signatures
        self.unchecked = unchecked
    }

    // MARK: what would be done

    public func offer(for tool: ExternalTool) async throws -> InstallOffer {
        let download = try download(of: tool)
        try checkThatNothingIsThere(download)
        switch download.source {
        case .gitHubRelease(let release, let files):
            return try await inOwnFolder { folder in
                let answer = folder.appending(component: "release.json")
                try await downloader.download(release, to: answer, from: download.hosts, limit: Self.textLimit) { _, _ in }
                let image = try Self.image(in: Data(contentsOf: answer), under: files, of: tool)
                return InstallOffer(tool: tool, address: image.address, bytes: image.bytes, destination: "the Applications folder", sha256: image.sha256)
            }
        case .installer(let address, let shell, let variables):
            return InstallOffer(
                tool: tool, address: address, destination: "your home folder",
                command: (variables.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" } + [shell, address.lastPathComponent]).joined(separator: " "))
        }
    }

    private struct Release: Decodable {
        struct Asset: Decodable {
            var name: String
            var address: String
            var size: Int64
            var digest: String?
            enum CodingKeys: String, CodingKey { case name, address = "browser_download_url", size, digest }
        }
        var assets: [Asset]
    }

    /// The one disk image in a release.
    private static func image(in answer: Data, under files: String, of tool: ExternalTool) throws -> (address: URL, bytes: Int64, sha256: String?) {
        let images = (try? JSONDecoder().decode(Release.self, from: answer))?.assets.filter { $0.name.hasSuffix(".dmg") } ?? []
        guard images.count == 1, let image = images.first, isUnder(files, image.address), let address = URL(string: image.address) else {
            throw InstallProblem("The current version of \(tool.displayName) for the Mac was not found among \(tool.maker ?? "its maker")’s releases.")
        }
        return (address, image.size, image.digest.flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil })
    }

    private static func isUnder(_ files: String, _ address: String) -> Bool { address.hasPrefix(files) && !address.contains("..") }

    private func download(of tool: ExternalTool) throws -> MakerDownload {
        guard let download = MakerDownload.of(tool) else { throw InstallProblem("This is not something 3-DPO can install.") }
        return download
    }

    private func place(of download: MakerDownload) -> URL {
        if case .installer = download.source { return places.home.appending(path: ".local/bin").appending(component: download.name) }
        return places.applications.appending(component: download.name)
    }

    private func checkThatNothingIsThere(_ download: MakerDownload) throws {
        let place = place(of: download)
        guard !Self.exists(place) else {
            throw InstallProblem("There is already something at \(shown(place)), which 3-DPO cannot use and does not replace. Move it to the Trash yourself if you do not need it, then try again.")
        }
    }

    /// Something of that name, even a link that leads nowhere.
    private static func exists(_ url: URL) -> Bool {
        var information = stat()
        return lstat(url.path, &information) == 0
    }

    private func shown(_ url: URL) -> String { url.path.replacing(places.home.path, with: "~") }

    // MARK: doing it

    public func install(_ offer: InstallOffer, report: @escaping @Sendable (InstallStep) -> Void) async throws {
        guard geteuid() != 0 else { throw InstallProblem("3-DPO does not install programs as an administrator.") }
        let download = try download(of: offer.tool)
        try checkThatNothingIsThere(download)
        try await inOwnFolder { folder in
            switch download.source {
            case .gitHubRelease(_, let files):
                guard Self.isUnder(files, offer.address.absoluteString) else { throw InstallProblem("The address is not one of \(download.identity.maker)’s.") }
                try await installApp(download, offer, in: folder, report)
            case .installer(let address, let shell, let variables):
                guard offer.address == address else { throw InstallProblem("The address is not one of \(download.identity.maker)’s.") }
                try await runInstaller(download, offer, shell, variables, in: folder, report)
            }
        }
    }

    // MARK: an app in a disk image

    private func installApp(_ download: MakerDownload, _ offer: InstallOffer, in folder: URL, _ report: @escaping @Sendable (InstallStep) -> Void) async throws {
        let image = folder.appending(component: "download.dmg")
        report(.downloading(received: 0, total: offer.bytes))
        try await downloader.download(offer.address, to: image, from: download.hosts, limit: Self.imageLimit) { report(.downloading(received: $0, total: $1 ?? offer.bytes)) }
        report(.checking)
        if let expected = offer.sha256 {
            guard try Self.sha256(of: image) == expected.lowercased() else { throw InstallProblem("What was downloaded is not the file \(download.identity.maker) published.") }
        }
        try await mounted(image, in: folder) { contents in
            let app = contents.appending(component: download.name)
            guard (try? FileManager.default.attributesOfItem(atPath: app.path))?[.type] as? FileAttributeType == .typeDirectory else {
                throw InstallProblem("\(offer.tool.displayName) was not in what was downloaded.")
            }
            try await signatures.check(app, is: download.identity)
            report(.copying)
            try await put(app, at: place(of: download), download.identity)
        }
    }

    /// Opens the image where only this looks, not on the desktop, and closes it again whatever happens.
    private func mounted(_ image: URL, in folder: URL, _ use: (URL) async throws -> Void) async throws {
        let point = folder.appending(component: "contents")
        try FileManager.default.createDirectory(at: point, withIntermediateDirectories: false)
        func detach() async {
            // In a task of its own, since a cancelled one runs nothing more.
            await Task.detached { _ = try? await ToolRun.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", point.path]) }.value
        }
        do {
            let opened = try await ToolRun.run(
                "/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", point.path, image.path])
            guard opened.status == 0 else { throw InstallProblem("What was downloaded could not be opened.") }
            try await use(point)
        } catch {
            await detach()
            throw error
        }
        await detach()
    }

    /// Copies an app that has passed its check, and lets it appear under its name only when the
    /// whole copy is there and has passed too. Fails if something of that name has appeared since.
    private func put(_ app: URL, at place: URL, _ identity: SigningIdentity) async throws {
        let files = FileManager.default
        let staging = place.deletingLastPathComponent().appending(component: ".3dpo-\(UUID().uuidString)")
        do { try files.createDirectory(at: staging, withIntermediateDirectories: false) } catch {
            throw InstallProblem("Your account may not add apps to \(shown(place.deletingLastPathComponent())).")
        }
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appending(component: place.lastPathComponent)
        let copied = try await ToolRun.run("/usr/bin/ditto", [app.path, copy.path])
        guard copied.status == 0 else { throw InstallProblem("The app could not be copied: \(copied.errors)") }
        try await signatures.check(copy, is: identity)
        try Task.checkCancellation()
        guard renamex_np(copy.path, place.path, UInt32(RENAME_EXCL)) == 0 else {
            throw InstallProblem("The app could not be put at \(shown(place)): \(String(cString: strerror(errno))).")
        }
    }

    private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var sum = SHA256()
        while let part = try handle.read(upToCount: 4_000_000), !part.isEmpty {
            try Task.checkCancellation()
            sum.update(data: part)
        }
        return sum.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: a maker's own installer

    private func runInstaller(
        _ download: MakerDownload, _ offer: InstallOffer, _ shell: String, _ variables: [String: String], in folder: URL,
        _ report: @escaping @Sendable (InstallStep) -> Void
    ) async throws {
        let script = folder.appending(component: offer.address.lastPathComponent)
        report(.downloading(received: 0, total: nil))
        try await downloader.download(offer.address, to: script, from: download.hosts, limit: Self.textLimit) { report(.downloading(received: $0, total: $1)) }
        report(.checking)
        // A page that says something went wrong is not an installer.
        guard try Data(contentsOf: script).starts(with: Data("#!/".utf8)) else { throw InstallProblem("What \(download.identity.maker) sent is not its installer.") }
        let program = place(of: download)
        // From here until its check the app will not use the program, even if the app is closed meanwhile.
        unchecked.add(offer.tool)
        do {
            report(.runningInstaller)
            // In the folder that holds nothing but the script, which is what the command shown says.
            let ran = try await ToolRun.run(shell, [script.lastPathComponent], environment: installerEnvironment.merging(variables) { $1 }, in: folder)
            guard ran.status == 0 else {
                let said = (ran.errors.isEmpty ? ran.output : ran.errors).split(separator: "\n").last.map { ": " + shown(String($0)) } ?? "."
                throw InstallProblem("\(download.identity.maker)’s installer stopped\(said)")
            }
            guard Self.exists(program) else { throw InstallProblem("\(download.identity.maker)’s installer finished, but \(offer.tool.displayName) is not at \(shown(program)).") }
            report(.checking)
            try await signatures.check(program.resolvingSymlinksInPath(), is: download.identity)
        } catch {
            // Nothing was there before, so whatever is there now came from this installer.
            if remove(program) { unchecked.remove(offer.tool) }
            throw error
        }
        unchecked.remove(offer.tool)
    }

    private func shown(_ text: String) -> String { text.replacing(places.home.path, with: "~") }

    /// What a new Terminal window would have, and nothing the app itself was started with, which
    /// can hold keys. There is no terminal and no other way to ask for a password.
    private var installerEnvironment: [String: String] {
        [
            "HOME": places.home.path, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": Self.loginShell,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR": NSTemporaryDirectory(), "LANG": "en_US.UTF-8",
        ]
    }

    private static var loginShell: String { getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) } ?? "/bin/zsh" }

    /// Removes a command and the file it leads to, where that is in the home folder. True if the command is gone.
    private func remove(_ program: URL) -> Bool {
        let file = program.resolvingSymlinksInPath()
        if file.path != program.path, file.path.hasPrefix(places.home.resolvingSymlinksInPath().path + "/") { try? FileManager.default.removeItem(at: file) }
        try? FileManager.default.removeItem(at: program)
        return !Self.exists(program)
    }

    // MARK: programs whose check was cut short

    /// Checks what an earlier run of the app installed and did not get to check. What does not
    /// pass stays unused.
    public func finishChecks() async {
        for tool in unchecked.tools {
            guard let download = MakerDownload.of(tool) else { continue }
            let program = place(of: download)
            if !Self.exists(program) {
                unchecked.remove(tool)
            } else if (try? await signatures.check(program.resolvingSymlinksInPath(), is: download.identity)) != nil {
                unchecked.remove(tool)
            }
        }
    }

    private func inOwnFolder<T>(_ work: (URL) async throws -> T) async throws -> T {
        let folder = places.scratch.appending(component: "3dpo-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await work(folder)
    }
}

/// The programs an installer has put in place and whose signature has not been checked yet. Kept
/// between runs of the app, so that quitting at the wrong moment does not let one through.
public struct UncheckedPrograms: @unchecked Sendable {
    // `UserDefaults` may be used from any thread, though it is not marked so.
    private let defaults: UserDefaults
    private static let key = "installsNotYetChecked"

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public var tools: Set<ExternalTool> { Set((defaults.stringArray(forKey: Self.key) ?? []).compactMap(ExternalTool.init)) }
    func add(_ tool: ExternalTool) { set(tools.union([tool])) }
    func remove(_ tool: ExternalTool) { set(tools.subtracting([tool])) }
    private func set(_ tools: Set<ExternalTool>) { defaults.set(tools.map(\.rawValue).sorted(), forKey: Self.key) }
}
