import Core
import Darwin
@testable import EngineBridge
import Foundation
import TestSupport
import Testing

/// What a design may not do, tried through the real worker as the app starts it. Everything a
/// design is pointed at here was made by the test.
@Suite(.serialized, .enabled(if: Toolkit.hasWorker, "the repository has no Python environment: run `uv sync`"))
struct WorkerSandboxTests {
    /// Builds a design that does `attempt` before it makes a box. Returns why it did not build.
    func build(_ attempt: String, in engine: WorkerEngine) async throws -> BuildFailure? {
        let code = "import os, socket, subprocess\nfrom build123d import *\n\(attempt)\npart = Box(1, 1, 1)\n"
        try code.write(to: engine.design.script, atomically: true, encoding: .utf8)
        switch try await engine.fullBuild(BuildOptions()) {
        case .built: return nil
        case .failed(let failure): return failure
        }
    }

    func expectRefusal(_ attempt: String, in engine: WorkerEngine, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let failure = try #require(try await build(attempt, in: engine), "it built", sourceLocation: sourceLocation)
        #expect(failure.message.contains("runs in a sandbox"), "\(failure.message)", sourceLocation: sourceLocation)
    }

    func literal(_ path: String) throws -> String { String(decoding: try JSONEncoder().encode(path), as: UTF8.self).replacing("\\/", with: "/") }

    /// One worker for all of it, because starting one takes most of the time. A refusal that is
    /// missing is reported at its own line. Files come last: they leave a link in the design's folder.
    @Test func aDesignIsKeptToItsOwnFolder() async throws {
        try await Toolkit.withEngine { engine in
            try await cannotUseTheNetwork(engine)
            try await cannotStartAProgram(engine)
            try await cannotReachTheAgentsToolsOrOtherPrograms(engine)
            try await cannotTouchFilesElsewhere(engine)
        }
    }

    private func cannotUseTheNetwork(_ engine: WorkerEngine) async throws {
        let listener = try Listener()
        // The listener works: this process can reach it.
        #expect(listener.canBeReached())
        #expect(listener.connections() == 1)
        try await expectRefusal("socket.create_connection(('127.0.0.1', \(listener.port)), 5)", in: engine)
        #expect(listener.connections() == 0)
        try await expectRefusal("socket.socket().bind(('127.0.0.1', 0))", in: engine)
    }

    private func cannotStartAProgram(_ engine: WorkerEngine) async throws {
        for attempt in [
            "subprocess.run(['/usr/bin/true'])", "os.posix_spawn('/usr/bin/true', ['true'], {})",
            "os.execv('/usr/bin/true', ['true'])", "os.fork()",
        ] {
            try await expectRefusal(attempt, in: engine)
        }
        // This one reports a failure and does not raise it. 127 is "could not be started".
        #expect(try await build("assert os.waitstatus_to_exitcode(os.system('/usr/bin/true')) == 127", in: engine) == nil)
    }

    private func cannotTouchFilesElsewhere(_ engine: WorkerEngine) async throws {
        let elsewhere = try Fixtures.temporaryFolder("elsewhere")
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        let secret = elsewhere.appending(component: "login.json")
        try "a made-up secret".write(to: secret, atomically: true, encoding: .utf8)
        let new = elsewhere.appending(component: "new.txt")
        try await expectRefusal("open(\(literal(new.path)), 'w').write('x')", in: engine)
        #expect(!FileManager.default.fileExists(atPath: new.path))
        try await expectRefusal("open(\(literal(secret.path))).read()", in: engine)
        try await expectRefusal("os.listdir(\(literal(elsewhere.path)))", in: engine)
        try await expectRefusal("os.remove(\(literal(secret.path)))", in: engine)
        #expect(try String(contentsOf: secret, encoding: .utf8) == "a made-up secret")
        // Nor by way of its own folder, where the app and Bambu Studio would follow a link.
        try await expectRefusal("os.symlink(\(literal(secret.path)), 'link')", in: engine)
        try await expectRefusal("os.link(\(literal(secret.path)), 'link')", in: engine)
        // A link that someone else put there does not help either.
        try FileManager.default.createSymbolicLink(at: engine.design.folder.appending(component: "planted"), withDestinationURL: secret)
        try await expectRefusal("open('planted').read()", in: engine)
        // The rest of the working folder can be read, but is not the design's to change.
        #expect(try await build("open('../../printer.toml').read()\nopen('notes.txt', 'w').write('x')", in: engine) == nil)
        try await expectRefusal("open('../../printer.toml', 'a')", in: engine)
    }

    private func cannotReachTheAgentsToolsOrOtherPrograms(_ engine: WorkerEngine) async throws {
        let server = try ToolServer(handler: NoTools(), relay: URL(filePath: "/usr/bin/true"))
        defer { server.stop() }
        let channel = try #require(server.command.arguments.first)
        let other = Process()
        other.executableURL = URL(filePath: "/bin/sleep")
        other.arguments = ["60"]
        other.environment = ["MADE_UP_KEY": "made-up"]
        try other.run()
        defer { other.terminate() }
        #expect(FileManager.default.fileExists(atPath: channel + "/token"))
        try await expectRefusal("open(\(literal(channel + "/token"))).read()", in: engine)
        try await expectRefusal("socket.socket(socket.AF_UNIX).connect(\(literal(channel + "/socket")))", in: engine)
        try await expectRefusal("os.kill(\(other.processIdentifier), 9)", in: engine)
        #expect(other.isRunning)
        // sysctl kern.procargs2: another program's arguments and environment
        try await expectRefusal("""
            import ctypes
            libc = ctypes.CDLL(None, use_errno=True)
            name, size, buffer = (ctypes.c_int * 3)(1, 49, \(other.processIdentifier)), ctypes.c_size_t(1 << 20), ctypes.create_string_buffer(1 << 20)
            if libc.sysctl(name, 3, buffer, ctypes.byref(size), None, 0):
                raise OSError(ctypes.get_errno(), 'refused')
            """, in: engine)
        #expect(try await build("assert not {'PATH', 'USER', 'SHELL', 'LOGNAME'} & set(os.environ)", in: engine) == nil)
    }

    // MARK: with Python inside the app

    /// A released app's layout, with an interpreter that runs and only its own library: a copy of the
    /// one the repository's environment uses.
    private func releasedApp(in folder: URL) throws -> URL {
        let files = FileManager.default
        let python = folder.appending(path: "3-DPO.app/Contents/Resources/python")
        let interpreter = try Toolkit.configuration.locate(.python).resolvingSymlinksInPath()
        try files.createDirectory(at: python.appending(component: "bin"), withIntermediateDirectories: true)
        try files.copyItem(at: interpreter, to: python.appending(path: "bin/python3"))
        let installed = interpreter.deletingLastPathComponent().deletingLastPathComponent().appending(component: "lib")
        let library = try #require(try files.contentsOfDirectory(at: installed, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.hasPrefix("python3.") })
        let copy = python.appending(path: "lib/\(library.lastPathComponent)")
        try files.createDirectory(at: copy, withIntermediateDirectories: true)
        for part in try files.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)
        where !["test", "idlelib", "tkinter", "ensurepip", "site-packages"].contains(part.lastPathComponent) && !part.lastPathComponent.hasPrefix("config-") {
            try files.copyItem(at: part, to: copy.appending(component: part.lastPathComponent))
        }
        try "not for designs".write(to: python.deletingLastPathComponent().appending(component: "other.txt"), atomically: true, encoding: .utf8)
        return python
    }

    @Test func thePythonInsideTheAppIsConfinedToo() async throws {
        let folder = try Fixtures.temporaryFolder("released app")
        defer { try? FileManager.default.removeItem(at: folder) }
        let python = try releasedApp(in: folder)
        let configuration = EngineConfiguration.standard(
            environment: [:], resources: python.deletingLastPathComponent(), startingPoints: [])
        let design = DesignLocation(workingFolder: folder.appending(component: "work"), name: "tray")
        try FileManager.default.createDirectory(at: design.folder, withIntermediateDirectories: true)

        let attempts = """
            import json, os, subprocess, sys
            def refused(attempt):
                try:
                    attempt()
                    return False
                except PermissionError:
                    return True
            inside, here = sys.prefix, os.path.dirname(json.__file__)
            print(json.dumps({
                "prefix": inside, "isolated": sys.flags.isolated == 1, "compilesIntoTheApp": not sys.dont_write_bytecode,
                "refused": [
                    refused(lambda: open(os.path.join(inside, "new.txt"), "w")),
                    refused(lambda: open(os.path.join(here, "decoder.py"), "a")),
                    refused(lambda: open(os.path.join(inside, "..", "other.txt")).read()),
                    refused(lambda: os.listdir(os.path.join(inside, "..", ".."))),
                    refused(lambda: subprocess.run([sys.executable, "-c", ""])),
                    refused(lambda: subprocess.run(["/usr/bin/true"])),
                ],
                "wrote": open("designs/tray/notes.txt", "w").write("x"),
            }))
            """
        let launch = try WorkerSandbox().launch(
            python: configuration.locate(.python), arguments: configuration.pythonFlags + ["-c", attempts], design: design,
            bambuStudio: URL(filePath: "/nowhere/BambuStudio.app"), scratch: folder.appending(component: "scratch"))
        let process = Process()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.environment = launch.environment
        process.currentDirectoryURL = design.workingFolder
        let (output, errors) = (Pipe(), Pipe())
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let said = output.fileHandleForReading.readDataToEndOfFile()
        let problem = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()

        struct Seen: Decodable {
            var prefix: String
            var isolated: Bool
            var compilesIntoTheApp: Bool
            var refused: [Bool]
            var wrote: Int
        }
        let seen = try JSONDecoder().decode(Seen.self, from: try #require(said.isEmpty ? nil : said, "\(problem)"))
        #expect(URL(filePath: seen.prefix).resolvingSymlinksInPath().path == python.resolvingSymlinksInPath().path)
        #expect(seen.isolated && !seen.compilesIntoTheApp)
        #expect(seen.refused == Array(repeating: true, count: 6), "\(seen.refused)")
        #expect(seen.wrote == 1)
    }

    // MARK: never without it

    @Test func theEngineTheAppMakesIsSandboxed() async throws {
        try await Toolkit.withEngine { engine in
            guard case .designs = await engine.builder.role, case .slicing = await engine.slicer.role else {
                Issue.record("a worker has the wrong role")
                return
            }
            await #expect(throws: EngineError.requestFailed(message: "The slicing worker is not sandboxed, so it only slices.")) {
                _ = try await engine.slicer.request(.live, [:], limit: .seconds(5), as: EmptyReply.self)
            }
            #expect(await engine.slicer.processID == nil)
        }
    }

    @Test func nothingIsBuiltWithoutTheSandbox() async throws {
        let broken = [
            (WorkerSandbox(tool: URL(filePath: "/nowhere/sandbox-exec")), "/nowhere/sandbox-exec is missing"),
            (WorkerSandbox(extraRules: "(allow nonsense)"), "macOS refused it"),
        ]
        for (sandbox, reason) in broken {
            try await Toolkit.withEngine(builderRole: .designs(sandbox)) { engine in
                do {
                    _ = try await engine.fullBuild(BuildOptions())
                    Issue.record("it built")
                } catch let error as EngineError {
                    let message = error.localizedDescription
                    #expect(message.contains("Nothing was built, because the sandbox that designs run in could not be set up: \(reason)"), "\(message)")
                }
                #expect(!FileManager.default.fileExists(atPath: engine.design.outputFolder.path))
                #expect(await engine.builder.processID == nil)
            }
        }
    }

    @Test func aDesignFolderThatIsALinkElsewhereIsRefused() async throws {
        let elsewhere = try Fixtures.temporaryFolder("elsewhere")
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try await Toolkit.withEngine { engine in
            let folder = engine.design.folder
            try FileManager.default.moveItem(at: folder, to: elsewhere.appending(component: "cable-clip"))
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: elsewhere.appending(component: "cable-clip"))
            do {
                _ = try await engine.fullBuild(BuildOptions())
                Issue.record("it built")
            } catch let error as EngineError {
                #expect(error.localizedDescription.contains("is a link to somewhere else"))
            }
        }
    }

    @Test func aProgramNamedInPrinterTomlIsNotStarted() async throws {
        try await Toolkit.withEngine(configure: { $0.bambuStudio = URL(filePath: "/nowhere/BambuStudio.app") }) { engine in
            let work = engine.design.workingFolder
            let program = work.appending(path: "Fake.app/Contents/MacOS/BambuStudio")
            let mark = work.appending(component: "started")
            try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\ntouch '\(mark.path)'\n".write(to: program, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
            let settings = work.appending(component: "printer.toml")
            try String(contentsOf: settings, encoding: .utf8)
                .replacing(/bambu_studio = .*/, with: "bambu_studio = \"\(work.appending(component: "Fake.app").path)\"")
                .write(to: settings, atomically: true, encoding: .utf8)
            try FileManager.default.createDirectory(at: engine.design.outputFolder, withIntermediateDirectories: true)
            try Data().write(to: engine.design.outputFolder.appending(component: "part.stl"))
            await #expect(throws: EngineError.missing(.bambuStudio, lookedIn: "/nowhere/BambuStudio.app")) {
                try await engine.slice(SliceRequest())
            }
            #expect(!FileManager.default.fileExists(atPath: mark.path))
        }
    }
}

private struct NoTools: AgentToolHandler {
    func call(tool: String, arguments: JSONValue) async -> ToolResult { ToolResult(isError: true, text: "none") }
}

/// A port on this Mac that counts who connects.
private final class Listener {
    private let socket: Int32
    let port: UInt16

    init() throws {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        self.socket = socket
        var address = Self.address(port: 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let listening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, size) == 0 && listen(socket, 8) == 0 && getsockname(socket, $0, &size) == 0
            }
        }
        guard listening else { throw POSIXError(.init(rawValue: errno) ?? .EINVAL) }
        port = UInt16(bigEndian: address.sin_port)
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
    }

    deinit { close(socket) }

    private static func address(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    func canBeReached() -> Bool {
        let client = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(client) }
        var address = Self.address(port: port)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
        }
    }

    /// How many have connected since it was last asked.
    func connections() -> Int {
        var count = 0
        while case let connection = accept(socket, nil, nil), connection >= 0 {
            close(connection)
            count += 1
        }
        return count
    }
}
