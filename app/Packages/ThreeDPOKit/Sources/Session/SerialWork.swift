import Foundation

/// Runs a design's geometry work one job at a time, in the order it was asked for. The engine
/// answers in order anyway; this keeps what the app does between its answers in order too, so
/// that a build, the iteration it becomes and the selection found in it are never interleaved
/// with the next change.
///
/// Once it is closed no job begins: one that was waiting is dropped, and adding one does nothing.
@MainActor
final class SerialWork {
    private var last: Task<Void, Never>?
    private var waiting = 0
    private(set) var isClosed = false

    /// True when nothing is running or queued.
    var isIdle: Bool { waiting == 0 }

    /// Adds a job behind the ones already queued. A job must not wait for another job it adds.
    ///
    /// - Returns: The job's answer, or `nil` if the work was closed before the job began.
    @discardableResult
    func add<Value: Sendable>(_ job: @escaping @MainActor () async -> Value) -> Task<Value?, Never> {
        guard !isClosed else { return Task { nil } }
        let previous = last
        waiting += 1
        let task = Task { @MainActor () -> Value? in
            await previous?.value
            let value = self.isClosed ? nil : await job()
            self.waiting -= 1
            return value
        }
        last = Task { @MainActor in _ = await task.value }
        return task
    }

    /// Lets the job that is running finish and begins no other.
    func close() {
        isClosed = true
    }
}
