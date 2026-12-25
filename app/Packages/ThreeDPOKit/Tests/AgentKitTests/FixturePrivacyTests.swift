import Core
import Foundation
import TestSupport
import Testing

/// The recordings under `Fixtures` were made in the owner's own sessions, on their Mac and with
/// their accounts. These tests fail if one is committed without being scrubbed.
///
/// A search only finds what it was told to look for: read a new recording as well.
@Suite struct FixturePrivacyTests {
    @Test func noFixtureHoldsAHomeFolderPath() throws {
        for file in try FixtureFile.all() {
            #expect(!file.text.contains("/Users/"), "\(file.name) holds a path under /Users/")
            #expect(!file.streamedText.contains("/Users/"), "\(file.name) holds a path under /Users/, split over several lines")
        }
    }

    @Test func noFixtureHoldsAnEmailAddress() throws {
        let address = try Regex(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#)
        for file in try FixtureFile.all() {
            for text in [file.text, file.streamedText] {
                if let found = text.firstMatch(of: address) {
                    Issue.record("\(file.name) holds an address: \(text[found.range])")
                }
            }
        }
    }

    /// The lists an agent prints when it starts describe the owner's own setup. The scrubber
    /// leaves a count in their place, and leaves the app's own tools and tool server alone.
    @Test func theOwnersListsHoldOnlyCounts() throws {
        let lists: Set = ["skills", "slash_commands", "commands", "plugins", "agents", "marketplaces", "disabledPluginIds"]
        let count = try Regex(#"<\d+ entr(y|ies) redacted>"#)
        let ours = "mcp__\(AgentTools.serverName)__"
        var counts = 0

        func name(of entry: Any) -> String {
            (entry as? String) ?? ((entry as? [String: Any])?["name"] as? String) ?? ""
        }
        func isCount(_ entry: Any) -> Bool { name(of: entry).wholeMatch(of: count) != nil }

        for file in try FixtureFile.all() {
            file.walk { object in
                for (key, value) in object {
                    guard let entries = value as? [Any] else { continue }
                    if lists.contains(key) {
                        #expect(entries.allSatisfy(isCount), "\(file.name): \"\(key)\" still lists its entries")
                        counts += entries.count
                    } else if key == "tools" {
                        let foreign = entries.compactMap { $0 as? String }.filter { $0.hasPrefix("mcp__") && !$0.hasPrefix(ours) }
                        #expect(foreign.isEmpty, "\(file.name): \"tools\" lists another server's tools")
                    } else if key == "mcp_servers" {
                        let foreign = entries.filter { name(of: $0) != AgentTools.serverName && !isCount($0) }
                        #expect(foreign.isEmpty, "\(file.name): \"mcp_servers\" lists another server")
                    }
                }
                if object["method"] as? String == "mcpServer/startupStatus/updated", let server = (object["params"] as? [String: Any])?["name"] as? String {
                    #expect(server == AgentTools.serverName || server.hasPrefix("<server "), "\(file.name) names another tool server")
                }
            }
        }
        // Claude prints these lists at the start of every turn, so a check that found none is not looking.
        #expect(counts > 0)
    }

    @Test func accountDetailsAreRemoved() throws {
        let id = try Regex(#"(stored_login_)?(chatgpt_?)?(account|organi[sz]ation|org|user|workspace|installation|device|machine)_?(uu)?id"#).ignoresCase()
        let named: Set = ["organization", "organizationName", "email", "emailAddress", "hostname", "subscriptionType", "planType", "plan_type", "credential_expires_at"]
        var removed = 0
        for file in try FixtureFile.all() {
            file.walk { object in
                for (key, value) in object {
                    guard let text = value as? String, !text.isEmpty else { continue }
                    if named.contains(key) || key.wholeMatch(of: id) != nil {
                        #expect(text == "<redacted>", "\(file.name): \"\(key)\" still has its value")
                        removed += 1
                    }
                }
                // Codex reports the Mac's name on the network here.
                if object["method"] as? String == "remoteControl/status/changed", let name = (object["params"] as? [String: Any])?["serverName"] as? String {
                    #expect(name == "<redacted>", "\(file.name) names the Mac")
                }
            }
        }
        #expect(removed > 0)
    }

    /// Only means something on the Mac the recordings were made on, which is where they are committed.
    @Test func noFixtureNamesThisMacOrItsUser() throws {
        // Words the recordings hold on purpose. Someone whose account is called one of these gets no check.
        let ordinary: Set = ["user", "host", "claude", "codex", "block", "recording"]
        var names: Set = [NSUserName(), FileManager.default.homeDirectoryForCurrentUser.lastPathComponent]
        names.formUnion(NSFullUserName().split(separator: " ").map(String.init))
        names.insert(String(ProcessInfo.processInfo.hostName.prefix { $0 != "." }))
        let wanted = Set(names.map { $0.lowercased() }).filter { $0.count >= 4 && !ordinary.contains($0) }

        for file in try FixtureFile.all() {
            for text in [file.text.lowercased(), file.streamedText.lowercased()] {
                for name in wanted where text.containsWord(name) {
                    Issue.record("\(file.name) holds a name from this Mac")
                }
            }
        }
    }

    /// The scrubber on a made-up recording, with a path and an address split over streamed lines.
    @Test func theScrubberJoinsStreamedTextBeforeItLooks() throws {
        let folder = try Fixtures.temporaryFolder("scrub")
        defer { try? FileManager.default.removeItem(at: folder) }
        let recorded = folder.appending(components: "recorded", "sample.jsonl")
        let scrubbed = folder.appending(components: "scrubbed", "sample.jsonl")
        try FileManager.default.createDirectory(at: recorded.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #"""
        {"type":"system","subtype":"init","cwd":"/Users/dana/work","skills":["one","two"],"slash_commands":["three"],"plugins":[{"name":"four","path":"/Users/dana/four"}],"tools":["Bash","mcp__mail__send","mcp__3dpo__3dpo_build"],"mcp_servers":[{"name":"3dpo","status":"connected"},{"name":"mail","status":"connected"}]}
        {"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}
        {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Saved to /Us"}}}
        {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ers/da"}}}
        {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"na/work/part.py for dana@exa"}}}
        {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"mple.com."}}}
        {"method":"item/agentMessage/delta","params":{"itemId":"message-1","delta":"It is in /Users/da"}}
        {"method":"item/agentMessage/delta","params":{"itemId":"message-1","delta":"na/work."}}
        {"event":{"type":"textDelta","text":"See /Users/d"}}
        {"event":{"type":"textDelta","text":"ana/work."}}
        {"account":{"email":"dana@example.com","organization":"Dana and Co","accountId":"acct_123","subscriptionType":"Large"}}

        """#.write(to: recorded, atomically: true, encoding: .utf8)

        #expect(try scrubber(["--check", recorded.path]).status == 1)
        let run = try scrubber([recorded.deletingLastPathComponent().path, scrubbed.deletingLastPathComponent().path])
        #expect(run.status == 0, "\(run.output)")
        #expect(try scrubber(["--check", scrubbed.path]).status == 0)

        let file = FixtureFile(name: "sample.jsonl", text: try String(contentsOf: scrubbed, encoding: .utf8))
        #expect(!file.text.lowercased().contains("dana"))
        #expect(!file.text.contains("/Users/"))
        #expect(file.streamedText == "Saved to ~/work/part.py for <redacted-email>.It is in ~/work.See ~/work.")
        let lines = file.text.split(separator: "\n")
        #expect(lines.count == 11)
        #expect(lines[0].contains(#""skills":["<2 entries redacted>"]"#))
        #expect(lines[0].contains(#""plugins":[{"name":"<1 entry redacted>"}]"#))
        #expect(lines[0].contains(#""tools":["Bash","mcp__3dpo__3dpo_build","<1 entry redacted>"]"#))
        #expect(lines[0].contains(#""cwd":"~/work""#))
        #expect(lines[10] == #"{"account":{"email":"<redacted>","organization":"<redacted>","accountId":"<redacted>","subscriptionType":"<redacted>"}}"#)
    }

    private func scrubber(_ arguments: [String]) throws -> (status: Int32, output: String) {
        // This file is app/Packages/ThreeDPOKit/Tests/AgentKitTests/FixturePrivacyTests.swift.
        var root = URL(filePath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["python3", root.appending(components: "scripts", "redact_recording.py").path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }
}

/// One file under `Fixtures`, as text. A mesh is bytes after its header, which read as nothing in particular.
struct FixtureFile {
    /// Its path below the fixtures folder.
    var name: String
    var text: String

    static func all() throws -> [FixtureFile] {
        let folder = Fixtures.folder.resolvingSymlinksInPath()
        let paths = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
        return try paths.compactMap { path in
            let file = folder.appending(path: path)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
            return FixtureFile(name: path, text: String(decoding: try Data(contentsOf: file), as: UTF8.self))
        }
    }

    /// Each line of a `.jsonl` file as a JSON value; nothing for any other file.
    var lines: [Any] {
        guard name.hasSuffix(".jsonl") else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: [.fragmentsAllowed]) }
    }

    /// Calls `visit` with every JSON object in the file, at any depth.
    func walk(_ visit: ([String: Any]) -> Void) {
        func descend(_ value: Any) {
            if let object = value as? [String: Any] {
                visit(object)
                object.values.forEach(descend)
            } else if let array = value as? [Any] {
                array.forEach(descend)
            }
        }
        lines.forEach(descend)
    }

    /// What the agent streamed, put back together. An agent sends its text and its tool input a
    /// few characters at a time, so a path or a name can be split over several lines.
    var streamedText: String {
        let pieces: Set = ["text", "delta", "partial_json", "thinking"]
        var out = ""
        func descend(_ value: Any) {
            if let object = value as? [String: Any] {
                for key in object.keys.sorted() {
                    if pieces.contains(key), let text = object[key] as? String {
                        out += text
                    } else if let inner = object[key] {
                        descend(inner)
                    }
                }
            } else if let array = value as? [Any] {
                array.forEach(descend)
            }
        }
        lines.forEach(descend)
        return out
    }
}

private extension String {
    /// True where `word` appears without a letter on either side.
    func containsWord(_ word: String) -> Bool {
        var from = startIndex
        while let found = range(of: word, range: from..<endIndex) {
            let before = found.lowerBound == startIndex ? nil : self[index(before: found.lowerBound)]
            let after = found.upperBound == endIndex ? nil : self[found.upperBound]
            if before?.isLetter != true, after?.isLetter != true { return true }
            from = found.upperBound
        }
        return false
    }
}
