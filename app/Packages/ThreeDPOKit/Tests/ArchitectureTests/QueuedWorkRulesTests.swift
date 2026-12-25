import Testing

/// A job in a design's queue may run long after it was asked for. Whether it still holds is said
/// by the ticket `SerialWork` gave it, and the document is changed only by functions that ask for
/// that ticket. These rules keep a second way from growing beside it.
@Suite struct QueuedWorkRules {
    /// A count of its own, compared by hand in each job, is what the ticket replaced: a job that
    /// left the comparison out compiled all the same.
    @Test func whatWasRestoredIsCountedOnlyByTheQueue() throws {
        #expect(try SourceLines.of("Session").filter { $0.text.contains("restorations") }.map(\.place) == [],
                "take the job's SerialWork.Ticket and ask it isCurrent")
    }

    @Test(arguments: [
        ("editor.record(", "addIteration"),
        ("editor.restore(", "restoreIteration"),
        ("editor.restoreVersion(", "addRestoredVersion"),
    ])
    func theDesignIsChangedInOnePlace(call: String, allowed: String) throws {
        var member = "", inside = 0, elsewhere: [String] = []
        for line in try SourceLines.of("Session") {
            // The type's own members, or a function outside any type: not what is declared in them.
            if let declared = line.text.firstMatch(of: /^(?: {4})?(?:[@\w()]+ )*(?:func|var|let|init|deinit|subscript|struct|class|enum|extension)\b ?(\w*)/) {
                member = String(declared.1)
            }
            guard line.text.contains(call) else { continue }
            if member == allowed { inside += 1 } else { elsewhere.append(line.place) }
        }
        #expect(elsewhere == [], "only Session.\(allowed) may call \(call)…), because it asks for the job's ticket: call that instead")
        #expect(inside == 1, "Session.\(allowed) is where \(call)…) is called; if it has another name now, say so here")
    }
}
