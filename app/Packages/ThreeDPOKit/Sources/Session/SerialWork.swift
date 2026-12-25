import Foundation

/// Runs a design's geometry work one job at a time, in the order it was asked for. The engine
/// answers in order anyway; this keeps what the app does between its answers in order too, so
/// that a build, the iteration it becomes and the selection found in it are never interleaved
/// with the next change.
///
/// What a job was asked for may no longer hold when its turn comes. Once the work is closed no
/// job begins: one that was waiting is dropped, and adding one does nothing. And each job has a
/// `Ticket` from when it was added, which is no longer current once an old version of the file
/// has been restored. What records or changes the design asks for that ticket.
@MainActor
final class SerialWork {
    /// Says when a job was asked for. Only adding a job makes one, so it cannot be made later,
    /// when the job already runs.
    @MainActor
    struct Ticket {
        private let work: SerialWork
        private let generation: Int

        fileprivate init(_ work: SerialWork) {
            self.work = work
            generation = work.generation
        }

        /// Whether the design is still the one the job was asked for: it has not been closed, and
        /// no old version of it restored. Ask again after every wait.
        var isCurrent: Bool { !work.isClosed && generation == work.generation }
    }

    /// A job that was added.
    @MainActor
    struct Job<Value: Sendable> {
        /// The job's own, for work that goes on after it, such as an agent's turn.
        let ticket: Ticket
        fileprivate let task: Task<Value?, Never>

        /// The job's answer, or `nil` if the work was closed before the job began.
        var value: Value? { get async { await task.value } }
    }

    private var last: Task<Void, Never>?
    /// How many jobs are running or queued.
    private(set) var waiting = 0
    private var generation = 0
    private(set) var isClosed = false

    /// True when nothing is running or queued.
    var isIdle: Bool { waiting == 0 }

    /// Adds a job behind the ones already queued. A job must not wait for another job it adds.
    @discardableResult
    func add<Value: Sendable>(_ job: @escaping @MainActor (Ticket) async -> Value) -> Job<Value> {
        let ticket = Ticket(self)
        guard !isClosed else { return Job(ticket: ticket, task: Task { nil }) }
        let previous = last
        waiting += 1
        let task = Task { @MainActor () -> Value? in
            await previous?.value
            let value = self.isClosed ? nil : await job(ticket)
            self.waiting -= 1
            return value
        }
        last = Task { @MainActor in _ = await task.value }
        return Job(ticket: ticket, task: task)
    }

    /// An old version of the file is being restored, past the jobs that are queued. They still
    /// run, and nothing they were asked for is put on top of it.
    func outdateTickets() {
        generation += 1
    }

    /// Lets the job that is running finish and begins no other.
    func close() {
        isClosed = true
    }
}
