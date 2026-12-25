import AppKit
@testable import AppUI
import Core
import TestSupport
import Testing

/// What VoiceOver says by itself while the design changes.
@MainActor @Suite(.serialized) struct AnnouncementTests {
    @Test func aTurnIsFollowedByEar() async {
        let window = await TestWindow(DesignFixtures.tray())
        var said: [Announcer.Announcement] = []
        window.controller.announce = { said.append($0) }
        func hear(_ change: (DesignState) -> Void) async -> [Announcer.Announcement] {
            said = []
            change(window.state)
            await window.settle()
            return said
        }
        // Progress is for whoever asks.
        #expect(await hear { $0.isTurnRunning = true; $0.activity = Activity(.agentWorking, "Claude is writing…") } == [])
        #expect(await hear { $0.activity = Activity(.agentWorking, "Building…") } == [])
        let card = PermissionCard(id: "p9", tool: "Bash", summary: "ls out")
        #expect(await hear {
            $0.transcript.append(TranscriptItem(.permission(card)))
            $0.activity = Activity(.waitingForUser, "Claude is waiting for you")
        } == [.init(text: "Claude is asking for permission: ls out", isUrgent: true)])
        #expect(await hear { $0.isTurnRunning = false; $0.activity = Activity(.slicing, "Slicing…") } == [.init(text: "Claude has finished.")])
        #expect(await hear { $0.activity = Activity(.idle, "Sliced", figures: DesignFixtures.slice(minutes: 49, grams: 36.2)) }
            == [.init(text: "Sliced, 49 min, 36.2 g, 39.1 ft")])
        #expect(await hear { $0.activity = Activity(.failed, "This value does not build") } == [.init(text: "This value does not build")])
        #expect(await hear { $0.selection = DesignFixtures.trayWithSelection().selection } == [.init(text: "Selected: Flat face facing up")])
        #expect(await hear { $0.selection = nil } == [])
    }

    @Test func openingADesignSaysNothing() async {
        let window = await TestWindow(DesignFixtures.trayTurnRunning())
        var announcer = Announcer()
        #expect(announcer.news(in: window.model) == [])
    }
}
