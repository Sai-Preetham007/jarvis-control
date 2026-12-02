import Foundation

/// After a spoken command, further commands are accepted without "Hey Jarvis" for a while.
public struct FollowUpWindow {
    private var until: TimeInterval = 0

    public init() {}

    /// Opens the window for `seconds` from `now`. 0 (or less) means off: it never opens.
    public mutating func open(now: TimeInterval, seconds: TimeInterval) {
        until = seconds > 0 ? now + seconds : 0
    }

    public mutating func close() { until = 0 }

    public func isOpen(now: TimeInterval) -> Bool { now < until }
}
