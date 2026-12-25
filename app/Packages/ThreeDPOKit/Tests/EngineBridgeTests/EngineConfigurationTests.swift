import Core
@testable import EngineBridge
import Foundation
import TestSupport
import Testing

/// An application bundle with a program in it that does nothing.
struct FakeApp {
    let folder: URL
    let url: URL

    init(executable: String) throws {
        folder = try Fixtures.temporaryFolder("fake-app")
        url = folder.appending(component: "\(executable).app")
        let program = url.appending(path: "Contents/MacOS/\(executable)")
        try FileManager.default.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        try makeProgram(at: program)
        let info = ["CFBundleExecutable": executable, "CFBundleIdentifier": "local.test.\(executable)", "CFBundleShortVersionString": "2.9"]
        try PropertyListEncoder().encode(info).write(to: url.appending(path: "Contents/Info.plist"))
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private func makeProgram(at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try "#!/bin/sh\n".write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

@Suite struct EngineConfigurationTests {
    @Test func findsTheToolkitAboveTheAppOrWhereTheVariableSays() throws {
        let folder = try Fixtures.temporaryFolder("toolkit")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "src/threedpo"), withIntermediateDirectories: true)
        try "".write(to: folder.appending(component: "pyproject.toml"), atomically: true, encoding: .utf8)
        let app = folder.appending(path: "app/build/3-DPO.app")
        let python = folder.appending(path: ".venv/bin/python").standardizedFileURL.path

        #expect(EngineConfiguration.standard(environment: [:], startingPoints: [app]).python?.path == python)
        #expect(EngineConfiguration.standard(environment: [:], startingPoints: [URL(filePath: "/")]).python == nil)
        let named = EngineConfiguration.standard(environment: ["THREEDPO_ROOT": "/elsewhere"], startingPoints: [app])
        #expect(named.python?.path == "/elsewhere/.venv/bin/python")
        let outright = EngineConfiguration.standard(environment: ["THREEDPO_ROOT": "/elsewhere", "THREEDPO_PYTHON": "/py"], startingPoints: [])
        #expect(outright.python?.path == "/py")
    }

    @Test func aReleasedAppUsesThePythonInsideIt() throws {
        let folder = try Fixtures.temporaryFolder("bundled")
        defer { try? FileManager.default.removeItem(at: folder) }
        // An app with Python in it that sits inside a checkout, as one just built does.
        try FileManager.default.createDirectory(at: folder.appending(path: "src/threedpo"), withIntermediateDirectories: true)
        try "".write(to: folder.appending(component: "pyproject.toml"), atomically: true, encoding: .utf8)
        let app = folder.appending(path: "app/build/3-DPO.app")
        let resources = app.appending(path: "Contents/Resources")
        let bundled = resources.appending(path: "python/bin/python3")
        func found(_ environment: [String: String] = [:]) -> EngineConfiguration {
            .standard(environment: environment, resources: resources, startingPoints: [app])
        }

        // With no Python in it, it is a development build.
        #expect(found().python?.path == folder.appending(path: ".venv/bin/python").standardizedFileURL.path)
        #expect(found().pythonFlags == ["-I"])

        try makeProgram(at: bundled)
        try "version_info = 3.12.9\n".write(to: resources.appending(path: "python/python-version.txt"), atomically: true, encoding: .utf8)
        #expect(found().status(of: .python) == .found(at: bundled, detail: "3.12.9"))
        // Isolated, and never adding compiled modules to the signed app.
        #expect(found().pythonFlags == ["-I", "-B"])
        #expect(found().workerArguments == ["-m", "threedpo.worker"])

        // What a developer names wins.
        #expect(found(["THREEDPO_PYTHON": "/py"]).python?.path == "/py")
        #expect(found(["THREEDPO_ROOT": "/elsewhere"]).python?.path == "/elsewhere/.venv/bin/python")
        #expect(found(["THREEDPO_PYTHON": "/py"]).pythonFlags == ["-I"])
    }

    @Test func aReleasedAppNeverSendsAnyoneToATerminalForPython() {
        let advice = ExternalTool.python.advice(isDevelopmentBuild: false)
        for word in ["uv", "THREEDPO", "Terminal", "toolkit", "folder"] { #expect(!advice.contains(word), "\(advice)") }
        #expect(advice.contains("Download 3-DPO again"))
        #expect(ExternalTool.python.advice(isDevelopmentBuild: true).contains("uv sync"))
    }

    @Test func reportsWhatIsInstalled() throws {
        let studio = try FakeApp(executable: "BambuStudio")
        defer { studio.remove() }
        try makeProgram(at: studio.folder.appending(path: "bin/claude"))
        try makeProgram(at: studio.folder.appending(path: "venv/bin/python"))
        try "home = /x\nversion_info = 3.12.9\n".write(to: studio.folder.appending(path: "venv/pyvenv.cfg"), atomically: true, encoding: .utf8)
        var configuration = EngineConfiguration.standard(
            environment: [
                "THREEDPO_BAMBU_STUDIO": studio.url.path, "THREEDPO_BAMBU_CONNECT": "/nowhere/Connect.app",
                "THREEDPO_PYTHON": studio.folder.appending(path: "venv/bin/python").path, "THREEDPO_CODEX": "/nowhere/codex",
                "PATH": studio.folder.appending(component: "bin").path,
            ],
            startingPoints: [])
        configuration.commandFolders = Array(configuration.commandFolders.prefix(1))
        let report = configuration.environmentReport()
        #expect(report.missing == [.bambuConnect, .codex])
        guard case .found(let app, "2.9") = report.tools[.bambuStudio], case .found(_, "3.12.9") = report.tools[.python],
              case .found(let claude, nil) = report.tools[.claude] else {
            Issue.record("\(report.tools)")
            return
        }
        #expect(app.path == studio.url.path)
        #expect(claude.lastPathComponent == "claude")
        #expect(throws: EngineError.missing(.codex, lookedIn: "/nowhere/codex")) { try configuration.locate(.codex) }
    }

    @Test(arguments: ExternalTool.allCases)
    func aMissingProgramSaysWhatToDo(tool: ExternalTool) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let nowhere = home.appending(component: "no-such-folder")
        let configuration = EngineConfiguration(
            python: nowhere.appending(component: "python"), bambuStudio: nowhere.appending(component: "Studio.app"),
            bambuConnect: nowhere.appending(component: "Connect.app"), commandFolders: [nowhere])
        do {
            _ = try configuration.locate(tool)
            Issue.record("it was found")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains("was not found. Looked in ~/no-such-folder"))
            #expect(message.contains("THREEDPO_"))
            #expect(!message.contains(home.path))
        }
    }
}
