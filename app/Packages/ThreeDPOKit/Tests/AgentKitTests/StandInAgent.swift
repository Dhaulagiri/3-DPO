@testable import AgentKit
import Core
import Foundation
import TestSupport
import Testing

/// A program that stands in for an agent. It writes a recorded stream, waiting for a line from
/// the app wherever the recording shows the host writing one, and notes what it was started with
/// and what it was sent. No agent runs.
final class StandInAgent {
    /// What the stand-in does besides playing its cases.
    struct Behaviour {
        /// The exit status once its input is closed.
        var exitStatus = 0
        /// Stops by itself, with these last words, after this many lines of this case.
        var dies: (inCase: String, afterLines: Int, saying: String, status: Int)?
        /// Never answers anything.
        var hangs = false
        /// Stays when its input is closed, as an agent in the middle of a turn does.
        var staysWhenClosed = false
    }

    let agent: AgentKind
    let folder: URL
    /// The working folder the session is given: a real one, which the recordings' is not.
    let work: URL
    let cases: [RecordedCase]

    var program: URL { folder.appending(path: "agent") }

    init(_ agent: AgentKind, cases names: [String], behaviour: Behaviour = Behaviour()) throws {
        self.agent = agent
        let made = try Fixtures.temporaryFolder("stand-in")
        // As the child will name it, so that there is one spelling of the path.
        folder = URL(filePath: try #require(realpath(made.path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        }))
        work = folder.appending(path: "work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let work = work
        cases = try names.map { try RecordedCase(agent, $0).moved(to: work) }

        var plan: [String: JSONValue] = [
            "exit": .number(Double(behaviour.exitStatus)), "hangs": .bool(behaviour.hangs), "stays": .bool(behaviour.staysWhenClosed),
            "cases": .array(cases.map { recorded in
                [
                    "name": .string(recorded.name),
                    "lines": .array(recorded.lines.map { .string(String(decoding: $0, as: UTF8.self)) }),
                    "waits": .array(recorded.sent.map { .number(Double($0.after)) }),
                ]
            }),
        ]
        if let dies = behaviour.dies {
            plan["dies"] = ["case": .string(dies.inCase), "lines": .number(Double(dies.afterLines)), "saying": .string(dies.saying), "status": .number(Double(dies.status))]
        }
        try JSONValue.object(plan).data().write(to: folder.appending(path: "plan.json"))
        try Data(Self.script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// What the stand-in noted, in order: `started`, then `received` for each line, then `closed`.
    func notes() throws -> [JSONValue] {
        let file = folder.appending(path: "notes.jsonl")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { try JSONValue(data: Data($0.utf8)) }
    }

    /// How it was started: arguments, environment, where, and by whom.
    func started() throws -> JSONValue { try #require(try notes().compactMap { $0["started"] }.first) }
    /// Every line the app wrote to it.
    func received() throws -> [JSONValue] { try notes().compactMap { $0["received"] } }
    func wasClosed() throws -> Bool { try notes().contains { $0["closed"] != nil } }

    /// How many lines from the app it has noted so far. It may be in the middle of noting one,
    /// so only whole lines of the file count.
    func receivedSoFar() -> Int {
        guard let noted = try? Data(contentsOf: folder.appending(path: "notes.jsonl")) else { return 0 }
        var lines = noted.split(separator: 0x0A, omittingEmptySubsequences: false)
        lines.removeLast()
        return lines.count { $0.starts(with: Data(#"{"received""#.utf8)) }
    }

    /// Waits until it has taken in `count` lines from the app. False if it stops before it has.
    func hasReceived(_ count: Int) async -> Bool {
        while receivedSoFar() < count {
            guard (try? isRunning()) != false else { return receivedSoFar() >= count }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return true
    }

    /// Whether the process it ran as is still there.
    func isRunning() throws -> Bool {
        let pid = pid_t(try #require(try started()["pid"]?.intValue))
        return kill(pid, 0) == 0
    }

    private static let script = #"""
        #!/usr/bin/env python3
        import json, os, signal, sys, time

        here = os.path.dirname(os.path.abspath(__file__))
        notes = open(os.path.join(here, "notes.jsonl"), "a")

        def note(kind, value):
            notes.write(json.dumps({kind: value}) + "\n")
            notes.flush()

        def read(path):
            try:
                with open(path) as file:
                    return file.read()
            except OSError:
                return None

        plan = json.load(open(os.path.join(here, "plan.json")))
        arguments = sys.argv[1:]
        files = {}
        if "--mcp-config" in arguments:
            files["tools"] = read(arguments[arguments.index("--mcp-config") + 1])
        home = os.environ.get("CODEX_HOME")
        if home:
            link = os.path.join(home, "auth.json")
            files["login"] = "a link" if os.path.islink(link) else "a file" if os.path.exists(link) else None
            files["settings"] = read(os.path.join(home, "config.toml"))
        note("started", {
            "arguments": arguments, "pid": os.getpid(), "parent": os.getppid(), "group": os.getpgrp(),
            "folder": os.getcwd(), "environment": dict(os.environ), "files": files,
        })

        if plan["hangs"]:
            time.sleep(600)
        dies = plan.get("dies")
        for case in plan["cases"]:
            lines, waits = case["lines"], case["waits"]
            for arrived in range(len(lines) + 1):
                if dies and dies["case"] == case["name"] and dies["lines"] == arrived:
                    sys.stderr.write(dies["saying"] + "\n")
                    sys.exit(dies["status"])
                for _ in range(waits.count(arrived)):
                    line = sys.stdin.readline()
                    if not line:
                        note("closed", case["name"])
                        if plan["stays"]:
                            signal.signal(signal.SIGTERM, signal.SIG_IGN)
                            time.sleep(600)
                        sys.exit(plan["exit"])
                    note("received", json.loads(line))
                if arrived < len(lines):
                    sys.stdout.write(lines[arrived] + "\n")
                    sys.stdout.flush()
        for line in sys.stdin:
            note("received", json.loads(line))
        note("closed", "")
        sys.exit(plan["exit"])

        """#
}

/// Drives a live session the way the recording host drove the agent.
enum LiveReplay {
    struct Outcome {
        /// The events of each case, as they came out of the session.
        var events: [String: [AgentEvent]] = [:]
        /// What a wire set up like the session's makes of the same cases.
        var expected: [String: Played] = [:]
        /// What the wire wrote, in order, for the whole run.
        var expectedWritten: [JSONValue] = []
    }

    /// Plays the stand-in's cases. Where the recording shows the host doing something, the same
    /// is done to the session at the same moment: once every event from before it has arrived,
    /// and once the stand-in has taken in everything written before it. The second matters where
    /// the wire writes something by itself just before: the events alone do not say that it has,
    /// and the host's message would otherwise sometimes go out first. `reference` is a wire set up
    /// like the session's own, to say what should come out.
    static func drive<Wire: AgentWire>(
        _ session: any AgentSession, _ standIn: StandInAgent, reference: Wire, events: inout AsyncStream<AgentEvent>.AsyncIterator
    ) async throws -> Outcome {
        var reference = reference
        var outcome = Outcome()
        for recorded in standIn.cases {
            let expected = Replay.play(recorded, through: &reference)
            var arrived: [AgentEvent] = []
            func wait(for count: Int) async throws {
                while arrived.count < count {
                    arrived.append(try #require(await events.next(), "\(recorded.name): the events ended after \(arrived.count) of \(count)"))
                }
            }
            for written in expected.written {
                try await wait(for: written.eventsBefore)
                let writtenBefore = outcome.expectedWritten.count
                #expect(await standIn.hasReceived(writtenBefore), "\(recorded.name): the stand-in stopped after \(standIn.receivedSoFar()) of \(writtenBefore) messages")
                switch Replay.action(of: written.recorded) {
                case .open: try await session.start()
                case .prompt(let text): try await session.send(text)
                case .cancel: await session.cancel()
                case .answer(let id, let answer): await session.answer(id, with: answer)
                case nil: break
                }
                if let wire = written.wire { outcome.expectedWritten.append(wire) }
            }
            try await wait(for: expected.events.count)
            outcome.events[recorded.name] = arrived
            outcome.expected[recorded.name] = expected
        }
        return outcome
    }
}
