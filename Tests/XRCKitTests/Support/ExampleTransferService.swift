import Foundation
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

// A made-up maintenance service, for testing the maintenance channel through XRCKit's engine: a long
// transfer of packets, acknowledged writes, a status read and notified, a remote that restarts when it is
// done. It is no real protocol of any remote; its UUIDs and formats exist only in these tests.

/// The remote's side: attached to a virtual remote as extra characteristics.
@MainActor
final class ExampleTransferService {
    static let control = UUID(uuidString: "7E570000-0000-4000-8000-000000000001")!
    static let data = UUID(uuidString: "7E570000-0000-4000-8000-000000000002")!
    static let status = UUID(uuidString: "7E570000-0000-4000-8000-000000000003")!
    static let attributes: Set<UUID> = [control, data, status]

    enum State: UInt8 {
        case idle = 0
        case receiving = 1
        case complete = 2
        case failed = 3
    }

    private(set) var state = State.idle
    private(set) var expected = 0
    private(set) var received = Data()
    /// Transfers completed, in order.
    private(set) var completed: [Data] = []
    /// Starts refused: the control write fails.
    var refusesStart = false
    /// Completion isn't notified (it can still be read).
    var silentCompletion = false
    /// The completion notification carries a value the client doesn't expect.
    var garbledCompletion = false
    /// The remote restarts once a transfer is complete.
    var restartsWhenComplete = false

    private weak var remote: SimulatedRemote?

    init(on remote: SimulatedRemote) {
        self.remote = remote
        remote.extraAttributes.formUnion(Self.attributes)
        publish(notify: false)
        remote.extraWriteHandler = { [weak self] attribute, data in self?.received(data, on: attribute) }
        // Like a remote that abandons an unfinished transfer when the link drops.
        remote.onLinkEnded = { [weak self] in
            guard let self, self.state == .receiving else { return }
            self.reset()
        }
        updateRefusal()
    }

    private func updateRefusal() {
        remote?.writeErrors[Self.control] = refusesStart ? .communicationFailed("refused") : nil
    }

    func refuseStarts(_ refused: Bool) {
        refusesStart = refused
        updateRefusal()
    }

    private func received(_ value: Data, on attribute: UUID) {
        switch attribute {
        case Self.control where value.first == 0x01 && value.count == 5:
            // A new start abandons any transfer in progress.
            expected = Int(value[value.startIndex + 1]) | Int(value[value.startIndex + 2]) << 8
                | Int(value[value.startIndex + 3]) << 16 | Int(value[value.startIndex + 4]) << 24
            received = Data()
            state = .receiving
            publish(notify: true)
        case Self.data where state == .receiving:
            received.append(value)
            if received.count > expected {
                state = .failed
                publish(notify: true)
            } else if received.count == expected {
                state = .complete
                completed.append(received)
                publish(notify: !silentCompletion)
                if restartsWhenComplete {
                    Task { @MainActor [weak self] in self?.remote?.restart() }
                }
            } else {
                publish(notify: false)
            }
        default:
            break
        }
    }

    private func reset() {
        state = .idle
        expected = 0
        received = Data()
        publish(notify: false)
    }

    private func publish(notify: Bool) {
        var value = Data([state.rawValue])
        withUnsafeBytes(of: UInt32(received.count).littleEndian) { value.append(contentsOf: $0) }
        remote?.extraValues[Self.status] = value
        guard notify else { return }
        remote?.send(garbledCompletion && state == .complete ? Data([0xFF]) : value, from: Self.status)
    }
}

/// The app's side: a transfer written on the maintenance channel only, as a maintenance app would.
@MainActor
enum ExampleTransfer {
    enum Failure: Error, Equatable {
        /// The maintenance channel failed or refused (busy, not connected, cancelled, timed out, refused).
        case channel(XRCError)
        /// The remote doesn't have the service.
        case missingService
        /// The remote reported a value the client can't read.
        case unexpectedStatus(Data)
        /// The remote didn't report the end in time.
        case noCompletion
        /// The remote reported a failure.
        case failedOnRemote
    }

    /// Sends `payload`; returns once the remote reports it complete. The session ends in every case.
    static func send(_ payload: Data, to remote: XRCRemote, clock: any EventClock,
                     completionTimeout: Duration = .seconds(5)) async throws(Failure) {
        let session: XRCMaintenanceSession
        do { session = try await remote.beginMaintenanceSession() } catch { throw .channel(error) }
        defer { session.end() }
        guard ExampleTransferService.attributes.allSatisfy(session.contains) else { throw .missingService }
        do {
            let statuses = try await session.notifications(from: ExampleTransferService.status)
            var start = Data([0x01])
            withUnsafeBytes(of: UInt32(payload.count).littleEndian) { start.append(contentsOf: $0) }
            try await session.write(start, to: ExampleTransferService.control)
            let length = try session.maximumWriteLength()
            var offset = payload.startIndex
            while offset < payload.endIndex {
                let end = payload.index(offset, offsetBy: length, limitedBy: payload.endIndex) ?? payload.endIndex
                try await session.write(payload[offset..<end], to: ExampleTransferService.data)
                offset = end
            }
            switch await firstFinal(of: statuses, clock: clock, timeout: completionTimeout) {
            case .value(let value) where value.count == 5 && value.first == ExampleTransferService.State.complete.rawValue:
                return
            case .value(let value) where value.count == 5 && value.first == ExampleTransferService.State.failed.rawValue:
                throw Failure.failedOnRemote
            case .value(let value):
                throw Failure.unexpectedStatus(value)
            case .ended:
                // The session ended: the link dropped.
                throw Failure.channel(.notConnected)
            case .timedOut:
                throw Failure.noCompletion
            }
        } catch let error as XRCError {
            throw .channel(error)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw .channel(.communicationFailed("\(error)"))
        }
    }

    private enum Outcome: Sendable {
        case value(Data)
        case ended
        case timedOut
    }

    /// The first status that isn't "receiving", the end of the stream, or the timeout, on `clock`.
    private static func firstFinal(of statuses: AsyncStream<Data>, clock: any EventClock,
                                   timeout: Duration) async -> Outcome {
        await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                for await value in statuses where value.first != ExampleTransferService.State.receiving.rawValue {
                    return .value(value)
                }
                return Task.isCancelled ? .timedOut : .ended
            }
            group.addTask {
                do { try await clock.sleep(for: timeout) } catch { return .ended }
                return .timedOut
            }
            let first = await group.next() ?? .ended
            group.cancelAll()
            return first
        }
    }
}
