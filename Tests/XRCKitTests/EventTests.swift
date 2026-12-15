import Foundation
import Testing
@testable import XRCKit

@MainActor
@Suite("Button events")
struct EventTests {
    private func connected() async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        try await h.select(a)
        return (h, a)
    }

    @Test("Press and release produce one event each, in order, and the state follows")
    func pressAndRelease() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.press()
        await h.settle()
        #expect(h.remote.isButtonPressed == true)
        a.release()
        await h.settle()
        #expect(h.remote.isButtonPressed != true)
        #expect(recorder.events == [.buttonPressed, .buttonReleased])
    }

    @Test("A duplicated notification doesn't trigger twice")
    func duplicate() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.press()
        await h.settle()
        let same = ButtonReport(isPressed: true, sequence: a.sequence).data
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button, value: same, receivedAt: .now))
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button, value: same, receivedAt: .now))
        await h.settle()
        #expect(recorder.events == [.buttonPressed])
    }

    @Test("A new sequence number with the same state doesn't trigger either")
    func sameStateNewSequence() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.press()
        await h.settle()
        let repeated = ButtonReport(isPressed: true, sequence: a.sequence &+ 2).data
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button, value: repeated, receivedAt: .now))
        await h.settle()
        #expect(recorder.events == [.buttonPressed])
    }

    @Test("The sequence number wraps around")
    func sequenceWraps() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        for _ in 0..<150 {
            a.press(); a.release()
            await h.settle(4)
        }
        await h.settle()
        #expect(recorder.events.count == 300)
        #expect(recorder.events.first == .buttonPressed)
        #expect(recorder.events.last == .buttonReleased)
    }

    @Test("No event at connection: the button already held is a state, not an event")
    func noFalseTriggerAtConnection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.press()
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events())
        try await h.select(a)
        #expect(h.remote.isButtonPressed == true)
        #expect(recorder.events.isEmpty)
        a.release()
        await h.settle()
        #expect(recorder.events == [.buttonReleased])
    }

    @Test("A press notified while the connection is being prepared isn't lost")
    func pressDuringPreparation() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events())
        // The notification for the press is queued before the response to the initial read is handled.
        a.afterButtonRead = { a.press() }
        try await h.select(a)
        #expect(h.remote.isButtonPressed == true)
        a.release()
        await h.settle()
        #expect(recorder.events == [.buttonPressed, .buttonReleased])
    }

    @Test("A notification older than the state read at connection is ignored")
    func olderNotificationIgnored() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.press(); a.release(); a.press()   // sequence 3, pressed
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events())
        try await h.select(a)
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button,
                                       value: ButtonReport(isPressed: false, sequence: 2).data, receivedAt: .now))
        await h.settle()
        #expect(h.remote.isButtonPressed == true)
        #expect(recorder.events.isEmpty)
    }

    @Test("No replay after reconnection")
    func noReplayAfterReconnection() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        a.leaveRange()
        await h.settle()
        // Presses while disconnected are never delivered.
        a.press(); a.release(); a.press()
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.isButtonPressed == true)
        #expect(recorder.events.isEmpty)
        a.release()
        await h.settle()
        #expect(recorder.events == [.buttonReleased])
    }

    @Test("Disconnection makes the button state unknown, without an event")
    func disconnectionResetsState() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.press()
        await h.settle()
        h.remote.disconnect()
        await h.settle()
        #expect(h.remote.isButtonPressed == nil)
        #expect(recorder.events == [.buttonPressed])
    }

    @Test("Notifications from another remote, or before the connection is ready, are ignored")
    func foreignAndEarlyNotifications() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events())
        let pressed = ButtonReport(isPressed: true, sequence: 9).data
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button, value: pressed, receivedAt: .now))
        try await h.select(a)
        h.central.inject(.valueUpdated(id: b.id, attribute: XRCProtocol.button, value: pressed, receivedAt: .now))
        await h.settle()
        #expect(recorder.events.isEmpty)
        #expect(h.remote.isButtonPressed != true)
    }

    @Test("Malformed notifications are ignored")
    func malformed() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        for bad in [Data(), Data([1]), Data([7, 1])] {
            h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button, value: bad, receivedAt: .now))
        }
        await h.settle()
        #expect(recorder.events.isEmpty)
    }

    @Test("Several subscribers each receive every event; one cancelling doesn't affect the others")
    func multipleSubscribers() async throws {
        let (h, a) = try await connected()
        let first = EventRecorder(h.remote.events())
        let second = EventRecorder(h.remote.events())
        let third = EventRecorder(h.remote.events())
        await h.settle()
        #expect(h.remote.hub.subscriberCount == 3)
        a.press()
        await h.settle()
        third.cancel()
        await h.settle()
        #expect(h.remote.hub.subscriberCount == 2)
        a.release()
        await h.settle()
        #expect(first.events == [.buttonPressed, .buttonReleased])
        #expect(second.events == [.buttonPressed, .buttonReleased])
        #expect(third.events == [.buttonPressed])
        #expect(third.finished)
    }

    @Test("A subscription made after an event doesn't receive it")
    func lateSubscriber() async throws {
        let (h, a) = try await connected()
        a.press()
        await h.settle()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        #expect(recorder.events.isEmpty)
    }

    @Test("Events older than maximumAge are dropped; nil keeps them")
    func staleEvents() async throws {
        let (h, a) = try await connected()
        let strict = EventRecorder(h.remote.events())
        let lenient = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        let old = ContinuousClock.now - .seconds(2)
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button,
                                       value: ButtonReport(isPressed: true, sequence: 1).data, receivedAt: old))
        await h.settle()
        #expect(strict.events.isEmpty)
        #expect(lenient.events == [.buttonPressed])
        // The state is still updated: only the delivery of the late event is skipped.
        #expect(h.remote.isButtonPressed == true)
    }

    @Test("A slow consumer doesn't receive events that waited too long")
    func slowConsumer() async throws {
        let (h, a) = try await connected()
        let stream = h.remote.events(maximumAge: .milliseconds(500))
        // Received 2 s before the consumer reads it, then a fresh one.
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button,
                                       value: ButtonReport(isPressed: true, sequence: 1).data,
                                       receivedAt: .now - .seconds(2)))
        await h.settle()
        a.press()   // no change: already pressed
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button,
                                       value: ButtonReport(isPressed: false, sequence: 2).data, receivedAt: .now))
        await h.settle()
        let reader = Task { () -> XRCEvent? in
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
        let watchdog = Task { try await Task.sleep(for: .seconds(5)); reader.cancel() }
        let first = await reader.value
        watchdog.cancel()
        #expect(first?.kind == .buttonReleased)
    }

    @Test("Reading never blocks forever once the remote is gone")
    func streamEndsWithRemote() async throws {
        var remote: XRCRemote? = Harness().remote
        let stream = try #require(remote).events()
        let reader = Task { var count = 0; for await _ in stream { count += 1 }; return count }
        await Task.yield()
        remote = nil
        let watchdog = Task { try await Task.sleep(for: .seconds(5)); reader.cancel() }
        #expect(await reader.value == 0)
        #expect(!watchdog.isCancelled)
        watchdog.cancel()
    }

    @Test("A burst keeps its order; a stream keeps at most the 32 newest unread events")
    func burst() async throws {
        let (h, a) = try await connected()
        let stream = h.remote.events(maximumAge: nil)
        for _ in 0..<20 { a.press(); a.release() }
        await h.settle()
        var received: [XRCEvent.Kind] = []
        var iterator = stream.makeAsyncIterator()
        for _ in 0..<EventHub.bufferSize { if let e = await iterator.next() { received.append(e.kind) } }
        #expect(received.count == 32)
        #expect(received.first == .buttonPressed)
        #expect(zip(received, received.dropFirst()).allSatisfy { $0 != $1 })
    }

    @Test("Cancelling the consuming task ends the subscription")
    func cancellation() async throws {
        let (h, a) = try await connected()
        let stream = h.remote.events()
        let task = Task { var n = 0; for await _ in stream { n += 1 }; return n }
        await h.settle()
        a.press()
        await h.settle()
        task.cancel()
        _ = await task.value
        await h.settle()
        #expect(h.remote.hub.subscriberCount == 0)
    }

    @Test("Events carry the remote's sequence numbers and the count of missed events")
    func sequenceInformation() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        a.press()
        await h.settle()
        // Two changes are lost (release, press), then a release arrives.
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button,
                                       value: ButtonReport(isPressed: false, sequence: a.sequence &+ 3).data,
                                       receivedAt: .now))
        await h.settle()
        #expect(recorder.events == [.buttonPressed, .buttonReleased])
        #expect(recorder.received[0].sequence == XRCEventSequence(number: 1, missedBefore: 0))
        #expect(recorder.received[1].sequence == XRCEventSequence(number: 4, missedBefore: 2))
        // No physical time is made up: this protocol doesn't timestamp events.
        #expect(recorder.received.allSatisfy { $0.occurredAt == nil })
    }

    @Test("The reception time is when Bluetooth delivered the notification")
    func receptionTime() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        let instant = ContinuousClock.now - .milliseconds(300)
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button,
                                       value: ButtonReport(isPressed: true, sequence: 1).data, receivedAt: instant))
        await h.settle()
        #expect(recorder.received.map(\.receivedAt) == [instant])
    }
}

@Suite("Event values and ages")
struct EventValueTests {
    @Test("An event time is an interval; its estimate is the middle")
    func eventTime() {
        let start = ContinuousClock.now
        let time = XRCEventTime(earliest: start, latest: start + .milliseconds(100))
        #expect(time.estimate == start + .milliseconds(50))
        #expect(time.uncertainty == .milliseconds(50))
        #expect(XRCEvent(kind: .tap, receivedAt: start).description == "tap")
        #expect(XRCEvent.Kind.magnetDetected.description == "magnet detected")
    }

    @Test("The age counts from the latest possible physical instant when known, from the reception otherwise")
    func minimumAge() {
        let now = ContinuousClock.now
        let received = XRCEvent(kind: .tap, receivedAt: now - .milliseconds(100))
        #expect(received.minimumAge(at: now) == .milliseconds(100))
        let timed = XRCEvent(kind: .tap, receivedAt: now - .milliseconds(100),
                             occurredAt: XRCEventTime(earliest: now - .seconds(3), latest: now - .seconds(2)))
        #expect(timed.minimumAge(at: now) == .seconds(2))
    }

    @Test("Streams drop events known to be too old, using the physical time when there is one")
    func hubUsesPhysicalTime() async {
        let hub = EventHub()
        let stream = hub.subscribe(maximumAge: .seconds(1))
        let now = ContinuousClock.now
        // Received just now, but happened 2 s ago (for example, held back by the remote): dropped.
        hub.yield(XRCEvent(kind: .buttonPressed, receivedAt: now,
                           occurredAt: XRCEventTime(earliest: now - .seconds(2), latest: now - .milliseconds(1500))))
        // Happened within the interval: kept, even though the interval is wide.
        hub.yield(XRCEvent(kind: .buttonReleased, receivedAt: now,
                           occurredAt: XRCEventTime(earliest: now - .seconds(3), latest: now - .milliseconds(200))))
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.kind == .buttonReleased)
    }
}
