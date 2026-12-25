import Testing

@testable import Session

@MainActor
@Suite struct SerialWorkTests {
    @Test func noJobBeginsOnceTheWorkIsClosed() async {
        let work = SerialWork(), gate = Gate()
        var ran: [String] = []
        let running = work.add { _ in ran.append("running"); await gate.wait(); return 1 }
        let waiting = work.add { _ in ran.append("waiting"); return 2 }
        while ran.isEmpty { await Task.yield() }
        work.close()
        let late = work.add { _ in ran.append("late"); return 3 }
        await gate.open()

        #expect(await running.value == 1)
        #expect(await waiting.value == nil)
        #expect(await late.value == nil)
        #expect(ran == ["running"])
        #expect(work.isIdle)
    }

    @Test func aTicketIsCurrentUntilAVersionIsRestoredOrTheWorkIsClosed() async {
        let work = SerialWork()
        let before = work.add { $0.isCurrent }
        work.outdateTickets()
        let after = work.add { $0.isCurrent }
        #expect(await before.value == false, "it was asked for before the version was restored")
        #expect(await after.value == true)
        #expect(!before.ticket.isCurrent)
        #expect(after.ticket.isCurrent)
        work.close()
        #expect(!after.ticket.isCurrent)
        #expect(!work.add { _ in }.ticket.isCurrent)
    }
}
