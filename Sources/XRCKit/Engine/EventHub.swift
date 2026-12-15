import Foundation
import Synchronization

/// Fans events out to independent subscribers. Each subscriber has its own buffer; one slow subscriber
/// never delays another.
final class EventHub: Sendable {
    static let bufferSize = 32

    private let subscribers = Mutex<[UUID: AsyncStream<XRCEvent>.Continuation]>([:])

    deinit {
        // Ends every stream, so that no consumer waits forever on a remote that no longer exists.
        let all = subscribers.withLock { $0 }
        for continuation in all.values { continuation.finish() }
    }

    var subscriberCount: Int { subscribers.withLock { $0.count } }

    func yield(_ event: XRCEvent) {
        let all = subscribers.withLock { Array($0.values) }
        for continuation in all { continuation.yield(event) }
    }

    /// A new, independent stream. Events known to be older than `maximumAge` when the consumer reads them
    /// are dropped.
    func subscribe(maximumAge: Duration?) -> AsyncStream<XRCEvent> {
        let (raw, continuation) = AsyncStream<XRCEvent>.makeStream(bufferingPolicy: .bufferingNewest(Self.bufferSize))
        let id = UUID()
        subscribers.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            self?.subscribers.withLock { _ = $0.removeValue(forKey: id) }
        }
        let box = IteratorBox(raw.makeAsyncIterator())
        return AsyncStream(unfolding: {
            while let event = await box.next() {
                if let maximumAge, event.minimumAge(at: .now) > maximumAge { continue }
                return event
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
    private var iterator: AsyncStream<XRCEvent>.Iterator
    init(_ iterator: AsyncStream<XRCEvent>.Iterator) { self.iterator = iterator }
    func next() async -> XRCEvent? { await iterator.next(isolation: nil) }
}
