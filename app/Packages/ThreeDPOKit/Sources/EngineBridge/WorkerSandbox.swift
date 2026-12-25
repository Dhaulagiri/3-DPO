import Core
import Darwin
import Foundation

/// The sandbox around the worker that runs design code and reads model files. Such code can
/// compute, read what a build needs and write in the design's own folder, and nothing else: no
/// network, no other programs, none of the user's other files. docs/worker-protocol.md has the
/// list for people.
///
/// This type is the only place that knows how it is done, which is with macOS's `sandbox-exec`.
/// Apple calls that tool deprecated, but it needs no entitlement and there is no replacement.
struct WorkerSandbox: Sendable {
    /// How to start a program: what `ChildProcess` needs.
    struct Launch {
        var executable: URL
        var arguments: [String]
        var environment: [String: String]
    }

    /// Why the sandbox cannot be set up. The worker is then not started at all.
    struct Unavailable: Error {
        var reason: String

        var message: String { "Nothing was built, because the sandbox that designs run in could not be set up: \(reason)." }
    }

    var tool = URL(filePath: "/usr/bin/sandbox-exec")
    /// Rules added after the usual ones, for tests.
    var extraRules = ""

    /// How to start `python` inside the sandbox. `scratch` is a folder of the app's own for this
    /// design, which the worker may also write: viewport meshes and temporary files go there.
    func launch(python: URL, arguments: [String], design: DesignLocation, bambuStudio: URL, scratch: URL) throws -> Launch {
        guard FileManager.default.isExecutableFile(atPath: tool.path) else { throw Unavailable(reason: "\(tool.path) is missing") }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        var links: Set<String> = []
        func resolved(_ url: URL) throws -> String {
            let (path, passed) = try Self.resolve(url)
            links.formUnion(passed)
            return path
        }
        let interpreter = try resolved(python)
        let environment = python.deletingLastPathComponent().deletingLastPathComponent()
        let code = try [environment, URL(filePath: interpreter).deletingLastPathComponent().deletingLastPathComponent()]
            .map(resolved) + Self.sourceFolders(of: environment).map(resolved)
        let work = try resolved(design.workingFolder)
        // The sandbox judges the design's folder by its real path, so it has to exist. An agent can
        // write in the working folder, so a link there must not widen what is allowed.
        var own = work
        for folder in [design.folder.deletingLastPathComponent(), design.folder] {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let next = try resolved(folder)
            guard (next as NSString).deletingLastPathComponent == own else {
                throw Unavailable(reason: "the design's folder is a link to somewhere else")
            }
            own = next
        }
        let temporary = try resolved(scratch)
        // Without Bambu Studio there is nothing to allow. The worker then says what is missing.
        let presets = try? resolved(bambuStudio.appending(path: "Contents/Resources/profiles"))

        // Paths are handed over as parameters and never become part of the profile's text.
        var parameters: [String: String] = [:]
        func filters(_ kind: String, _ name: String, _ paths: [String]) -> String {
            paths.enumerated().map { index, path in
                parameters["\(name)\(index)"] = path
                return "(\(kind) (param \"\(name)\(index)\"))"
            }.joined(separator: " ")
        }
        let readable = code + [work, temporary] + (presets.map { [$0] } ?? [])
        let home = try Self.resolve(FileManager.default.homeDirectoryForCurrentUser).path
        if let tooWide = readable.first(where: { (home + "/").hasPrefix($0 == "/" ? $0 : $0 + "/") }) {
            throw Unavailable(reason: "it would have to let designs read all of \(abbreviatingHome(tooWide))")
        }
        let profile = """
            (version 1)
            (deny default)
            ; Not covered by the default: without this, other programs' environments can be read.
            (deny process-info*)

            ; The interpreter itself. Nothing may fork, so nothing else can be started.
            (allow process-exec \(filters("literal", "PYTHON", [interpreter])))
            (allow file-read* file-map-executable \(filters("subpath", "CODE", code)))

            ; dyld opens the root folder. The fonts are for designs with text.
            (allow file-read* (literal "/") (subpath "/System/Library/Fonts"))
            (allow file-read* \(filters("subpath", "READ", Array(readable.dropFirst(code.count)))))
            ; Finding the way to those folders, but not listing what is beside them.
            (allow file-read-metadata \(filters("path-ancestors", "ABOVE", [work, temporary])))
            \(links.isEmpty ? "" : "(allow file-read-metadata \(filters("literal", "LINK", links.sorted())))")

            (allow file-write* \(filters("subpath", "WRITE", [own, temporary])))
            ; Programs outside the sandbox use these folders, so no link may lead them elsewhere.
            (deny file-write-create (require-not (require-any (vnode-type REGULAR-FILE) (vnode-type DIRECTORY))))
            ; The worker sends what a design prints there.
            (allow file-write-data (literal "/dev/null"))

            ; What os.uname() and the number of processors are read from.
            (allow sysctl-read (sysctl-name-prefix "hw.")
              (sysctl-name "kern.ostype" "kern.osrelease" "kern.version" "kern.hostname"))
            \(extraRules)
            """
        return Launch(
            executable: tool,
            arguments: ["-p", profile] + parameters.sorted { $0.key < $1.key }.flatMap { ["-D", "\($0.key)=\($0.value)"] }
                + [python.path] + arguments,
            // Not the app's own environment, which can hold keys.
            environment: [
                "HOME": temporary, "TMPDIR": temporary,
                // matplotlib starts `system_profiler` to list fonts unless it keeps to its own.
                "MPLCONFIGDIR": temporary + "/matplotlib", "MPL_IGNORE_SYSTEM_FONTS": "1",
            ])
    }

    /// Whether a worker that ended before it was ready was stopped by the sandbox tool itself.
    static func refusal(in errorOutput: String) -> Unavailable? {
        errorOutput.hasPrefix("sandbox-exec:") ? Unavailable(reason: "macOS refused it (\(abbreviatingHome(errorOutput)))") : nil
    }

    // MARK: finding the folders

    /// Folders that the environment takes modules from besides its own: the toolkit's source.
    private static func sourceFolders(of environment: URL) -> [URL] {
        let files = FileManager.default
        func contents(_ folder: URL) -> [URL] { (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        return contents(environment.appending(component: "lib"))
            .flatMap { contents($0.appending(component: "site-packages")) }.filter { $0.pathExtension == "pth" }
            .flatMap { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline).map(String.init) }
            .filter { $0.hasPrefix("/") && files.fileExists(atPath: $0) }.map { URL(filePath: $0) }
    }

    /// A path with every link followed, as the kernel sees it, and the links on the way.
    private static func resolve(_ url: URL) throws -> (path: String, links: [String]) {
        var (path, links, rest) = ("", [String](), url.path.split(separator: "/").map(String.init))
        while !rest.isEmpty {
            let name = rest.removeFirst()
            if name == "." { continue }
            if name == ".." {
                path = (path as NSString).deletingLastPathComponent
                if path == "/" { path = "" }
                continue
            }
            let next = path + "/" + name
            var target = [CChar](repeating: 0, count: Int(PATH_MAX))
            let length = readlink(next, &target, target.count - 1)
            guard length >= 0 else {
                path = next
                continue
            }
            links.append(next)
            guard links.count <= 32 else { throw Unavailable(reason: "\(abbreviatingHome(url.path)) is a link that leads nowhere") }
            let destination = String(decoding: target[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if destination.hasPrefix("/") { path = "" }
            rest = destination.split(separator: "/").map(String.init) + rest
        }
        guard let real = realpath(path.isEmpty ? "/" : path, nil) else {
            throw Unavailable(reason: "\(abbreviatingHome(url.path)) cannot be found")
        }
        defer { free(real) }
        return (String(cString: real), links)
    }
}
