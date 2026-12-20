import Foundation
@testable import XRCKit

/// Collects the values of one stream in the background.
@MainActor
final class StreamRecorder<Value: Sendable> {
    private(set) var received: [Value] = []
    private(set) var finished = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Value>) {
        task = Task { @MainActor [weak self] in
            for await value in stream { self?.received.append(value) }
            self?.finished = true
        }
    }

    func cancel() { task?.cancel() }
}
