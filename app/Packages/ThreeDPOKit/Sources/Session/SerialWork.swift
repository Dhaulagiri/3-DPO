import Foundation

/// Runs a design's geometry work one job at a time, in the order it was asked for. The engine
/// answers in order anyway; this keeps what the app does between its answers in order too, so
/// that a build, the iteration it becomes and the selection found in it are never interleaved
/// with the next change.
@MainActor
final class SerialWork {
    private var last: Task<Void, Never>?
    private var waiting = 0

    /// True when nothing is running or queued.
    var isIdle: Bool { waiting == 0 }

    /// Adds a job behind the ones already queued. A job must not wait for another job it adds.
    @discardableResult
    func add<Value: Sendable>(_ job: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        let previous = last
        waiting += 1
        let task = Task { @MainActor in
            await previous?.value
            let value = await job()
            self.waiting -= 1
            return value
        }
        last = Task { @MainActor in _ = await task.value }
        return task
    }
}
