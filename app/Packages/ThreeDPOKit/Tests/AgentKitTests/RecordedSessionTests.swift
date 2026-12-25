import Core
import Foundation
import TestSupport
import Testing

/// What the recording session left under `Fixtures`: that each case is there for each agent, and
/// that the scripted sessions load and hang together.
@Suite struct RecordedSessionTests {
    /// The six cases each agent was recorded doing, and the start-ups before and after the restart.
    static let required = ["start", "build", "permission-allowed", "permission-refused", "cancel", "follow-up", "resume-start", "resume"]
    static let alsoClaude = ["shell-read-only", "shell-read-only-2", "after-cancel", "cancel-permission"]
    static let alsoCodex = ["shell-in-sandbox", "tool-refused", "cancel-permission", "resume-build", "tool-allowed-for-session", "tool-allowed-always"]

    static let sessions = AgentKind.allCases.flatMap { agent in
        ["", "-resumed", "-permissions", "-cancel"].map { "block-\(agent.rawValue)\($0)" }
    }

    @Test(arguments: AgentKind.allCases) func everyCaseHasWhatTheAgentWroteAndWhatItWasSent(agent: AgentKind) throws {
        for name in Self.required + (agent == .claude ? Self.alsoClaude : Self.alsoCodex) {
            let received = try Fixtures.rawStream(agent, name)
            #expect(!received.isEmpty, "\(agent) \(name)")
            for line in received {
                #expect((try? JSONSerialization.jsonObject(with: Data(line.utf8))) is [String: Any], "\(agent) \(name): a line that is not a JSON object")
            }
            // What the host sent, each with how many of the agent's lines had arrived by then.
            var last = 0
            for line in try Fixtures.rawStream(agent, "\(name).sent") {
                let message = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
                let after = try #require(message["after"] as? Int)
                #expect(message["sent"] is [String: Any])
                #expect(after >= last && after <= received.count, "\(agent) \(name): sent out of order")
                last = after
            }
        }
    }

    @Test(arguments: sessions) func scriptedSessionsLoadAndHangTogether(name: String) throws {
        let session = try Fixtures.scriptedSession(name)
        #expect(name.hasPrefix("block-\(session.manifest.agent.rawValue)"))
        #expect(session.manifest.design == "block")
        #expect(!session.turns.isEmpty)

        for (number, turn) in session.turns.enumerated() {
            let turnName = "\(name) turn \(number + 1)"
            #expect(!turn.prompt.isEmpty)
            guard case .event(.turnFinished(let result)) = turn.steps.last else {
                Issue.record("\(turnName) does not end with turnFinished")
                continue
            }
            var asked: Set<String> = []
            var started: Set<String> = []
            var cancelled = false
            for (index, step) in turn.steps.enumerated() {
                switch step {
                case .event(.permission(let request)):
                    asked.insert(request.id)
                case .event(.toolStarted(let id, _, _)):
                    started.insert(id)
                case .event(.toolFinished(let id, _, _)):
                    #expect(started.remove(id) != nil, "\(turnName): a tool finished that never started")
                case .event(.permissionWithdrawn(let id)):
                    #expect(asked.remove(id) != nil, "\(turnName): a request withdrawn that was never made")
                case .awaitPermission(let id, let recorded):
                    #expect(asked.remove(id) != nil, "\(turnName): an answer to a request that was never made")
                    #expect(recorded != nil)
                case .awaitCancel:
                    cancelled = true
                case .write(let write):
                    #expect(write.path == "designs/block/part.py")
                    #expect(try !session.content(of: write).isEmpty)
                case .tool(let call):
                    #expect(AgentTools.all.map(\.name).contains(call.name))
                    if call.interrupted == true {
                        // the cancel that stopped it comes next
                        #expect(turn.steps[index + 1] == .awaitCancel)
                    }
                case .event:
                    break
                }
            }
            #expect(started.isEmpty, "\(turnName): a tool was left running")
            #expect(asked.isEmpty, "\(turnName): a request was left waiting")
            #expect((result.status == .cancelled) == cancelled, "\(turnName): the turn's end does not match its cancel")
            #expect(result.status != .failed)
        }
    }

    /// The resumed session carries on under the id the first one was given.
    @Test(arguments: AgentKind.allCases) func theResumedSessionKeepsItsID(agent: AgentKind) throws {
        func sessionID(_ name: String) throws -> String? {
            for case .event(.sessionStarted(let id, _)) in try Fixtures.scriptedSession(name).turns[0].steps { return id }
            return nil
        }
        let first = try #require(try sessionID("block-\(agent.rawValue)"))
        #expect(try sessionID("block-\(agent.rawValue)-resumed") == first)
    }

    /// Played in order, a session's files end where the recording did: the hole at 8 mm.
    @Test(arguments: AgentKind.allCases) func theFollowUpWidensTheHole(agent: AgentKind) throws {
        let session = try Fixtures.scriptedSession("block-\(agent.rawValue)")
        let writes = session.turns.flatMap(\.steps).compactMap { step -> ScriptedSession.FileWrite? in
            if case .write(let write) = step { write } else { nil }
        }
        #expect(writes.count == 2)
        let texts = try writes.map { String(decoding: try session.content(of: $0), as: UTF8.self) }
        #expect(texts.first?.contains("HOLE_DIAMETER = 6") == true)
        #expect(texts.last?.contains("HOLE_DIAMETER = 8") == true)
    }
}
