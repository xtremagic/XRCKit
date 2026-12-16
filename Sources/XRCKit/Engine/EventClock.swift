/// The time of every delay of the engine: tap windows, event ages, timeouts, retries, screen intervals and
/// haptic estimates. `package`: XRCKitTesting provides a virtual clock.
package protocol EventClock: Sendable {
    /// The current instant, on the clock that stamps ``XRCEvent/receivedAt``.
    var now: ContinuousClock.Instant { get }
    /// Suspends until `deadline`. Throws if the calling task is cancelled. Runs on the caller's actor, so
    /// that a virtual clock resumes its sleepers there, in order.
    nonisolated(nonsending) func sleep(until deadline: ContinuousClock.Instant) async throws
}

extension EventClock {
    /// Suspends for `duration` from now. Throws if the calling task is cancelled.
    nonisolated(nonsending) package func sleep(for duration: Duration) async throws {
        try await sleep(until: now + duration)
    }
}

/// The continuous clock: the one Core Bluetooth notifications are stamped with.
package struct SystemEventClock: EventClock {
    package init() {}

    package var now: ContinuousClock.Instant { .now }

    nonisolated(nonsending) package func sleep(until deadline: ContinuousClock.Instant) async throws {
        try await Task.sleep(until: deadline, tolerance: .milliseconds(2), clock: .continuous)
    }
}
