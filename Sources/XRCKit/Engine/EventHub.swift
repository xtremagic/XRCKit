import Foundation
import Synchronization

/// Fans events out to independent subscribers. Each subscriber has its own buffer, tap mode and tap
/// window; one slow subscriber never delays another.
final class EventHub: Sendable {
    static let bufferSize = 32

    let clock: any EventClock
    private let subscribers = Mutex<[UUID: EventSubscriber]>([:])

    init(clock: any EventClock = SystemEventClock()) {
        self.clock = clock
    }

    deinit {
        // Ends every stream, so that no consumer waits forever on a remote that no longer exists.
        let all = subscribers.withLock { $0 }
        for subscriber in all.values { subscriber.finish() }
    }

    var subscriberCount: Int { subscribers.withLock { $0.count } }

    /// Subscribers holding a tap until its window ends (tests).
    var heldTapCount: Int { snapshot().filter(\.isHoldingTap).count }

    /// Delivers `event` to every subscriber. `arbitrate` is false when the remote already reports exclusive
    /// gestures.
    func yield(_ event: XRCEvent, arbitrate: Bool = true) {
        for subscriber in snapshot() { subscriber.receive(event, arbitrate: arbitrate) }
    }

    /// The connection ended: taps still held are dropped, never delivered later.
    func connectionEnded() {
        for subscriber in snapshot() { subscriber.reset() }
    }

    /// A new, independent stream. Events known to be older than `maximumAge` when the consumer reads them
    /// are dropped; the time a tap was deliberately held doesn't count. `tapWindow` nil: taps are delivered
    /// as reported (``XRCTapMode/immediate``).
    func subscribe(maximumAge: Duration?, tapWindow: Duration?) -> AsyncStream<XRCEvent> {
        let (raw, continuation) = AsyncStream<TapArbiter.Delivery>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.bufferSize))
        let subscriber = EventSubscriber(continuation: continuation, clock: clock,
                                         arbiter: tapWindow.map { TapArbiter(window: $0) })
        let id = UUID()
        subscribers.withLock { $0[id] = subscriber }
        continuation.onTermination = { [weak self, weak subscriber] _ in
            subscriber?.end()
            self?.subscribers.withLock { _ = $0.removeValue(forKey: id) }
        }
        let box = IteratorBox(raw.makeAsyncIterator())
        let clock = self.clock
        return AsyncStream(unfolding: {
            while let delivery = await box.next() {
                if let maximumAge, delivery.event.minimumAge(at: clock.now) - delivery.heldFor > maximumAge { continue }
                return delivery.event
            }
            return nil
        }, onCancel: {
            continuation.finish()
        })
    }

    private func snapshot() -> [EventSubscriber] {
        subscribers.withLock { Array($0.values) }
    }
}

/// One stream: its buffer and, in exclusive mode, its tap arbiter and the timer that releases a held tap.
final class EventSubscriber: Sendable {
    private struct State {
        var arbiter: TapArbiter?
        var timer: Task<Void, Never>?
        var timerDeadline: ContinuousClock.Instant?
        /// The stream ended: no timer is started any more.
        var isFinished = false
    }

    private let continuation: AsyncStream<TapArbiter.Delivery>.Continuation
    private let clock: any EventClock
    private let state: Mutex<State>

    init(continuation: AsyncStream<TapArbiter.Delivery>.Continuation, clock: any EventClock, arbiter: TapArbiter?) {
        self.continuation = continuation
        self.clock = clock
        self.state = Mutex(State(arbiter: arbiter))
    }

    var isHoldingTap: Bool { state.withLock { $0.arbiter?.held != nil } }

    func receive(_ event: XRCEvent, arbitrate: Bool) {
        state.withLock { state in
            guard var arbiter = state.arbiter else {
                continuation.yield(TapArbiter.Delivery(event: event, heldFor: .zero))
                return
            }
            // Delivered under the lock, so that a timer firing at the same moment can't reorder events.
            for delivery in arbiter.receive(event, arbitrate: arbitrate) { continuation.yield(delivery) }
            state.arbiter = arbiter
            schedule(&state)
        }
    }

    func reset() {
        state.withLock { state in
            state.arbiter?.reset()
            schedule(&state)
        }
    }

    /// The stream ended: cancels the timer, and no new one is started (a tap may still be received while
    /// the hub removes this subscriber).
    func end() {
        state.withLock { state in
            state.isFinished = true
            state.timer?.cancel()
            state.timer = nil
            state.timerDeadline = nil
        }
    }

    func finish() {
        end()
        continuation.finish()
    }

    private func expire() {
        state.withLock { state in
            // Usually the timer that called; cancelling it then has no effect. If a newer timer replaced it
            // just as it fired, that one is cancelled and scheduled again below.
            state.timer?.cancel()
            state.timer = nil
            state.timerDeadline = nil
            guard var arbiter = state.arbiter else { return }
            for delivery in arbiter.expire(at: clock.now) { continuation.yield(delivery) }
            state.arbiter = arbiter
            schedule(&state)
        }
    }

    /// Keeps one timer, set to the held tap's deadline.
    private func schedule(_ state: inout State) {
        let deadline = state.isFinished ? nil : state.arbiter?.deadline
        guard deadline != state.timerDeadline else { return }
        state.timer?.cancel()
        state.timer = nil
        state.timerDeadline = deadline
        guard let deadline else { return }
        let clock = self.clock
        state.timer = Task { [weak self] in
            // A little after the deadline, so that a double tap received in time but still on its way to
            // this subscriber isn't overtaken by the timer.
            do { try await clock.sleep(until: deadline + TapArbiter.timerGrace) } catch { return }
            self?.expire()
        }
    }
}

/// Holds the iterator of one subscriber. `AsyncStream(unfolding:)` calls its closure serially, so the
/// iterator is never used concurrently.
private final class IteratorBox: @unchecked Sendable {
    private var iterator: AsyncStream<TapArbiter.Delivery>.Iterator
    init(_ iterator: AsyncStream<TapArbiter.Delivery>.Iterator) { self.iterator = iterator }
    func next() async -> TapArbiter.Delivery? { await iterator.next(isolation: nil) }
}
