import Testing

@testable import Session

@MainActor
@Suite struct SerialWorkTests {
    @Test func noJobBeginsOnceTheWorkIsClosed() async {
        let work = SerialWork(), gate = Gate()
        var ran: [String] = []
        let running = work.add { ran.append("running"); await gate.wait(); return 1 }
        let waiting = work.add { ran.append("waiting"); return 2 }
        while ran.isEmpty { await Task.yield() }
        work.close()
        let late = work.add { ran.append("late"); return 3 }
        await gate.open()

        #expect(await running.value == 1)
        #expect(await waiting.value == nil)
        #expect(await late.value == nil)
        #expect(ran == ["running"])
        #expect(work.isIdle)
    }
}
