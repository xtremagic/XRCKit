import Foundation
import Synchronization

/// Fans events out to independent subscribers. Each subscriber has its own buffer; one slow subscriber
/// never delays another.
final class EventHub: Sendable {
    struct Stamped: Sendable {
        let event: XRCEvent
        /// When Bluetooth delivered the notification to XRCKit (monotonic clock, keeps counting while the
        /// device sleeps). Not the moment the button physically moved: the protocol carries no timestamp.
        let receivedAt: ContinuousClock.Instant
    }

    static let bufferSize = 32

    private let subscribers = Mutex<[UUID: AsyncStream<Stamped>.Continuation]>([:])

    deinit {
        // Ends every stream, so that no consumer waits forever on a remote that no longer exists.
        let all = subscribers.withLock { $0 }
        for continuation in all.values { continuation.finish() }
    }

    var subscriberCount: Int { subscribers.withLock { $0.count } }

    func yield(_ stamped: Stamped) {
        let all = subscribers.withLock { Array($0.values) }
        for continuation in all { continuation.yield(stamped) }
    }

    /// A new, independent stream. Events older than `maximumAge` when the consumer reads them are dropped.
    func subscribe(maximumAge: Duration?) -> AsyncStream<XRCEvent> {
        let (raw, continuation) = AsyncStream<Stamped>.makeStream(bufferingPolicy: .bufferingNewest(Self.bufferSize))
        let id = UUID()
        subscribers.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.subscribers.withLock { _ = $0.removeValue(forKey: id) }
        }
        let box = IteratorBox(raw.makeAsyncIterator())
        return AsyncStream(unfolding: {
            while let stamped = await box.next() {
                if let maximumAge, ContinuousClock.now - stamped.receivedAt > maximumAge { continue }
                return stamped.event
            }
            return nil
        }, onCancel: {
            continuation.finish()
        })
    }
}

/// Holds the iterator of one subscriber. `AsyncStream(unfolding:)` calls its closure serially, so the
/// iterator is never used concurrently.
private final class IteratorBox: @unchecked Sendable {
    private var iterator: AsyncStream<EventHub.Stamped>.Iterator
    init(_ iterator: AsyncStream<EventHub.Stamped>.Iterator) { self.iterator = iterator }
    func next() async -> EventHub.Stamped? { await iterator.next(isolation: nil) }
}
