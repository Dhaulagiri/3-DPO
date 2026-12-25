import Core
import EngineBridge
import Foundation
import Synchronization

/// Keys kept in memory. No test and no scripted launch touches the Keychain.
public final class MemoryKeyStore: APIKeyStore {
    private let kept = Mutex<[AgentKind: APIKey]>([:])
    /// What every call fails with, to play a Keychain that says no.
    public let refusal: InstallProblem?

    public init(_ keys: [AgentKind: APIKey] = [:], refusal: InstallProblem? = nil) {
        self.refusal = refusal
        kept.withLock { $0 = keys }
    }

    private func allowed() throws { if let refusal { throw refusal } }
    public func hasKey(for agent: AgentKind) throws -> Bool { try key(for: agent) != nil }
    public func key(for agent: AgentKind) throws -> APIKey? {
        try allowed()
        return kept.withLock { $0[agent] }
    }
    public func save(_ key: APIKey, for agent: AgentKind) throws {
        try allowed()
        kept.withLock { $0[agent] = key }
    }
    public func remove(for agent: AgentKind) throws {
        try allowed()
        kept.withLock { $0[agent] = nil }
    }
}

/// Serves files it was given in place of the network, in pieces, so that progress shows.
public final class StandInDownloader: FileDownloader {
    private let files: [String: Data]
    private let pace: Duration
    private let noted = Mutex<[URL]>([])

    /// - Parameters:
    ///   - files: What each address holds. Anything else is not there.
    ///   - pace: How long each of the twenty pieces takes.
    public init(_ files: [String: Data], pace: Duration = .zero) {
        self.files = files
        self.pace = pace
    }

    /// Every address asked for.
    public var asked: [URL] { noted.withLock { $0 } }

    public func download(
        _ address: URL, to file: URL, from hosts: Set<String>, limit: Int64, progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        noted.withLock { $0.append(address) }
        guard address.scheme == "https", let host = address.host(), hosts.contains(host) else { throw InstallProblem("The stand-in was asked for an address it may not use.") }
        guard let data = files[address.absoluteString] else { throw InstallProblem("The server answered that the file is not there (404).") }
        guard data.count <= limit else { throw InstallProblem("The file is larger than it should be.") }
        for piece in 1...20 {
            try await Task.sleep(for: pace)
            progress(Int64(data.count * piece / 20), Int64(data.count))
        }
        try data.write(to: file)
    }
}

/// Accepts whatever its rule says, in place of asking macOS who signed something. Generated files
/// have no maker's signature, so a whole install can only be played with one of these.
public struct StandInSignatures: SignatureChecking {
    private let rule: @Sendable (URL, SigningIdentity) -> InstallProblem?
    public init(_ rule: @escaping @Sendable (URL, SigningIdentity) -> InstallProblem? = { _, _ in nil }) { self.rule = rule }
    public func check(_ item: URL, is identity: SigningIdentity) async throws {
        if let problem = rule(item, identity) { throw problem }
    }
}

/// Made-up downloads, generated on the spot: programs that print a line and do nothing else.
public enum StandInPrograms {
    /// An app folder with a program in it.
    public static func makeApp(at app: URL, identifier: String, version: String = "9.9.9") throws {
        let programs = app.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: programs, withIntermediateDirectories: true)
        let information: [String: String] = [
            "CFBundleIdentifier": identifier, "CFBundleExecutable": "standin", "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: information, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
        let program = programs.appending(component: "standin")
        try Data("#!/bin/sh\necho stand-in\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    /// A disk image that holds one app, as a maker's download does.
    public static func diskImage(app name: String, identifier: String) throws -> Data {
        let folder = try Fixtures.temporaryFolder("stand-in-image")
        defer { try? FileManager.default.removeItem(at: folder) }
        let contents = folder.appending(component: "contents"), image = folder.appending(component: "image.dmg")
        try makeApp(at: contents.appending(component: name), identifier: identifier)
        let process = try ChildProcess(
            executable: URL(filePath: "/usr/bin/hdiutil"),
            arguments: ["create", "-quiet", "-srcfolder", contents.path, "-volname", "Stand-in", "-format", "UDZO", image.path],
            environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"], workingFolder: folder)
        process.closeInput()
        // An image of one small app takes about a second. The limit is for a Mac that is very busy.
        let limit = Date.now.addingTimeInterval(120)
        while process.exit == nil, Date.now < limit { usleep(20_000) }
        guard process.exit?.status == 0 else { throw InstallProblem("The stand-in disk image could not be made.") }
        return try Data(contentsOf: image)
    }

    /// An installer that leaves a program where the makers' own do, as a link in `~/.local/bin`,
    /// and nothing outside the home folder it is given.
    public static func installer(of command: String) -> Data {
        Data("""
            #!/bin/sh
            set -eu
            mkdir -p "$HOME/.local/share/\(command)" "$HOME/.local/bin"
            env > "$HOME/installer-environment.txt"
            printf '#!/bin/sh\\necho stand-in\\n' > "$HOME/.local/share/\(command)/\(command)"
            chmod 755 "$HOME/.local/share/\(command)/\(command)"
            ln -s "$HOME/.local/share/\(command)/\(command)" "$HOME/.local/bin/\(command)"
            echo done

            """.utf8)
    }

    /// GitHub's answer about the latest release of Bambu Studio, with only what the app reads.
    public static func release(image: Data, address: String, sha256: String?) -> Data {
        var asset: [String: Any] = ["name": URL(string: address)!.lastPathComponent, "browser_download_url": address, "size": image.count]
        asset["digest"] = sha256.map { "sha256:\($0)" }
        return (try? JSONSerialization.data(withJSONObject: ["assets": [asset, ["name": "Other.AppImage", "browser_download_url": "https://github.com/other", "size": 1]]])) ?? Data()
    }
}
