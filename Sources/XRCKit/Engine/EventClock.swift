/// The time used by event streams: tap windows and event ages. `package`: tests provide a manual clock.
package protocol EventClock: Sendable {
    /// The current instant, on the clock that stamps ``XRCEvent/receivedAt``.
    var now: ContinuousClock.Instant { get }
    /// Suspends until `deadline`. Throws if the calling task is cancelled.
    func sleep(until deadline: ContinuousClock.Instant) async throws
}

/// The continuous clock: the one Core Bluetooth notifications are stamped with.
struct SystemEventClock: EventClock {
    var now: ContinuousClock.Instant { .now }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await Task.sleep(until: deadline, tolerance: .milliseconds(2), clock: .continuous)
    }
}
