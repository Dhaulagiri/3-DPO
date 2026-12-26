import Foundation

/// How long the agent has worked on the turn in progress. It stands still while the agent waits
/// for the user, so that the time is only time spent working.
public struct WorkClock: Hashable, Sendable {
    /// The time worked before the clock last stood still.
    private var banked: TimeInterval = 0
    /// `nil` while the clock stands still.
    private var runningSince: Date?

    public init(startingAt date: Date) {
        runningSince = date
    }

    public func worked(at date: Date) -> TimeInterval {
        banked + max(0, runningSince.map { date.timeIntervalSince($0) } ?? 0)
    }

    public mutating func pause(at date: Date) {
        banked = worked(at: date)
        runningSince = nil
    }

    public mutating func resume(at date: Date) {
        if runningSince == nil { runningSince = date }
    }

    /// The count beside the status while the agent works: "0:42", "1:02:03".
    public static func count(_ seconds: TimeInterval) -> String {
        Duration.seconds(Int(seconds)).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
    }

    /// A time in words: "8 s", "2 min 10 s", "1 h 4 min".
    public static func words(_ seconds: TimeInterval) -> String {
        let seconds = Int(seconds.rounded())
        if seconds < 60 { return "\(seconds) s" }
        if seconds < 3600 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds / 3600) h \(seconds % 3600 / 60) min"
    }
}
