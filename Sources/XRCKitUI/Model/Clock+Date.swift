#if os(iOS)
import Foundation

extension Duration {
    /// The duration in seconds, as a `TimeInterval`.
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    /// The duration in whole milliseconds, rounded.
    var milliseconds: Int { Int((timeInterval * 1000).rounded()) }
}

extension ContinuousClock.Instant {
    /// The wall-clock date of this instant, by its distance from `now`. Good to about a millisecond.
    func date(now: ContinuousClock.Instant = .now, nowDate: Date = .now) -> Date {
        nowDate.addingTimeInterval(-(now - self).timeInterval)
    }
}
#endif
