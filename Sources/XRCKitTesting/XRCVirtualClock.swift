import Foundation
import Synchronization
import XRCKit

/// A clock that moves only when it is told to.
///
/// Every delay of the `XRCRemote` created by an ``XRCSimulator`` with ``XRCSimulator/Timing/manual``
/// timing runs on it: tap windows, timeouts, reconnection delays, screen intervals, playback estimates and
/// the virtual remotes' own timings. Nothing waits for real time: ``XRCSimulator/advance(by:)`` moves the
/// clock to each deadline in turn and lets the work due then run.
public final class XRCVirtualClock: EventClock, Sendable {
    private struct Sleeper {
        let deadline: ContinuousClock.Instant
        let order: Int
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: ContinuousClock.Instant
        var sleepers: [UUID: Sleeper] = [:]
        var order = 0
    }

    private let state: Mutex<State>

    /// A clock that starts at `start`.
    public init(start: ContinuousClock.Instant = .now) {
        state = Mutex(State(now: start))
    }

    /// The current instant. `XRCEvent.receivedAt` of simulated events uses it.
    public var now: ContinuousClock.Instant { state.withLock { $0.now } }

    /// The earliest instant a task is waiting for, if any.
    public var nextDeadline: ContinuousClock.Instant? {
        state.withLock { $0.sleepers.values.map(\.deadline).min() }
    }

    /// The number of tasks waiting on the clock.
    public var waitingTaskCount: Int { state.withLock { $0.sleepers.count } }

    package var sleeperCount: Int { waitingTaskCount }

    nonisolated(nonsending) package func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resumeNow: Bool = state.withLock { state in
                    if deadline <= state.now || Task.isCancelled { return true }
                    state.order += 1
                    state.sleepers[id] = Sleeper(deadline: deadline, order: state.order, continuation: continuation)
                    return false
                }
                if resumeNow {
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { continuation.resume() }
                }
            }
        } onCancel: {
            let sleeper = state.withLock { $0.sleepers.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Wakes the one task that waits for the earliest deadline at or before `instant` (the first to wait,
    /// among equal deadlines), moving the clock to that deadline. Returns `false` if no task is due.
    package func wakeNext(upTo instant: ContinuousClock.Instant) -> Bool {
        let next: Sleeper? = state.withLock { state in
            guard let (id, sleeper) = state.sleepers
                .filter({ $0.value.deadline <= instant })
                .min(by: { ($0.value.deadline, $0.value.order) < ($1.value.deadline, $1.value.order) })
            else { return nil }
            state.sleepers.removeValue(forKey: id)
            if sleeper.deadline > state.now { state.now = sleeper.deadline }
            return sleeper
        }
        next?.continuation.resume()
        return next != nil
    }

    /// Moves the clock to `instant` (never backwards) and wakes at once every task whose deadline is
    /// reached. The woken tasks may then run in any order: prefer ``XRCSimulator/advance(by:)``, which
    /// wakes them one at a time, in deadline order, and lets each run before the next.
    public func advance(to instant: ContinuousClock.Instant) {
        let due: [Sleeper] = state.withLock { state in
            if instant > state.now { state.now = instant }
            let now = state.now
            let ready = state.sleepers.filter { $0.value.deadline <= now }
            for id in ready.keys { state.sleepers.removeValue(forKey: id) }
            return ready.values.sorted { ($0.deadline, $0.order) < ($1.deadline, $1.order) }
        }
        for sleeper in due { sleeper.continuation.resume() }
    }

    /// Moves the clock forward by `duration`. See ``advance(to:)``.
    public func advance(by duration: Duration) {
        advance(to: now + duration)
    }
}
