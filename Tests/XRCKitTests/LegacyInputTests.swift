import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

/// Firmware 2.1.x inputs: no numbering, no timestamp, levels that start from 0 at boot, tap pulses.
@MainActor
@Suite("Firmware 2.1.x inputs")
struct LegacyInputTests {
    private func connected(prepare: (SimulatedRemote) -> Void = { _ in }) async throws -> (Harness, SimulatedRemote, EventRecorder) {
        let world = SimulatedWorld()
        let a = world.add("XRC", firmware: .legacy212)
        prepare(a)
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events(maximumAge: nil, taps: .immediate))
        try await h.select(a)
        return (h, a, recorder)
    }

    @Test("Nothing reported since boot: states unknown, no event at connection")
    func unknownAtConnection() async throws {
        let (h, _, recorder) = try await connected()
        #expect(h.remote.isButtonPressed == nil)
        #expect(h.remote.isMagnetDetected == nil)
        #expect(recorder.events.isEmpty)
    }

    @Test("Press and release: events in order, states known from the first press")
    func pressRelease() async throws {
        let (h, a, recorder) = try await connected()
        a.press()
        await h.settle()
        #expect(h.remote.isButtonPressed == true)
        a.release()
        await h.settle()
        #expect(h.remote.isButtonPressed == false)
        #expect(recorder.events == [.buttonPressed, .buttonReleased])
        // No numbering and no physical time on this firmware: nothing made up.
        #expect(recorder.received.allSatisfy { $0.sequence == nil && $0.occurredAt == nil })
    }

    @Test("A state read as set is trusted, without an event; its change is an event")
    func setBitAtConnection() async throws {
        let (h, a, recorder) = try await connected { $0.press() }
        #expect(h.remote.isButtonPressed == true)
        #expect(recorder.events.isEmpty)
        a.release()
        await h.settle()
        #expect(recorder.events == [.buttonReleased])
    }

    @Test("A clear bit may be stale: the state stays unknown (button held at boot)")
    func buttonHeldAtBoot() async throws {
        let (h, a, recorder) = try await connected { $0.holdAtBoot() }
        #expect(h.remote.isButtonPressed == nil)
        // The release of the wake press is reported as a clear bit: no event, state still unknown.
        a.release()
        await h.settle()
        #expect(h.remote.isButtonPressed == nil)
        #expect(recorder.events.isEmpty)
        a.press()
        await h.settle()
        #expect(recorder.events == [.buttonPressed])
        #expect(h.remote.isButtonPressed == true)
    }

    @Test("A magnet present at boot stays unknown until it is detected again; no false removal")
    func magnetAtBoot() async throws {
        let (h, a, recorder) = try await connected { $0.magnetAtBoot() }
        a.press()   // the notification carries magnet = 0, stale
        await h.settle()
        #expect(h.remote.isMagnetDetected == nil)
        a.setMagnet(false)
        await h.settle()
        #expect(h.remote.isMagnetDetected == nil)
        a.setMagnet(true)
        await h.settle()
        a.setMagnet(false)
        await h.settle()
        #expect(recorder.events == [.buttonPressed, .magnetDetected, .magnetRemoved])
        #expect(h.remote.isMagnetDetected == false)
    }

    @Test("Taps are pulses: one event each, and their level bits are ignored")
    func taps() async throws {
        let (h, a, recorder) = try await connected { $0.magnetAtBoot() }
        a.tap()
        a.tap()
        a.notifyDoubleTap()
        await h.settle()
        #expect(recorder.events == [.tap, .tap, .doubleTap])
        #expect(h.remote.isMagnetDetected == nil)
        #expect(h.remote.isButtonPressed == nil)
    }

    @Test("During a vibration taps are lost and a changed input is reported once, at its end, as it is then")
    func blockedDuringVibration() async throws {
        let (h, a, recorder) = try await connected()
        try await h.remote.vibrate(.long)
        a.press()
        a.release()
        a.press()
        a.tap()
        await h.settle()
        #expect(recorder.events.isEmpty)
        a.finishVibration()
        await h.settle()
        #expect(recorder.events == [.buttonPressed])
    }

    @Test("A click during a vibration is lost: the button is up again when the firmware looks")
    func clickDuringVibration() async throws {
        let (h, a, recorder) = try await connected()
        try await h.remote.vibrate(.long)
        a.press()
        a.release()
        a.finishVibration()
        await h.settle()
        #expect(recorder.events.isEmpty)
        #expect(h.remote.isButtonPressed == nil)
    }

    @Test("No replay after reconnection; the state read shows what changed meanwhile")
    func noReplay() async throws {
        let (h, a, recorder) = try await connected()
        a.leaveRange()
        await h.settle()
        a.press(); a.release(); a.tap(); a.press()
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.isButtonPressed == true)
        #expect(recorder.events.isEmpty)
    }

    @Test("A press notified while the connection is prepared is applied after the state read")
    func pressDuringPreparation() async throws {
        let (h, a, recorder) = try await connected { remote in remote.afterInputStateRead = { remote.press() } }
        #expect(h.remote.isButtonPressed == true)
        #expect(recorder.events == [.buttonPressed])
        a.release()
        await h.settle()
        #expect(recorder.events == [.buttonPressed, .buttonReleased])
    }

    @Test("A restart of the remote empties its Event value: states unknown again, no event")
    func restart() async throws {
        let (h, a, recorder) = try await connected { $0.press() }
        #expect(h.remote.isButtonPressed == true)
        a.restart()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.isButtonPressed == nil)
        #expect(recorder.events.isEmpty)
    }

    @Test("A burst while preparing keeps the newest notifications")
    func burstDuringPreparation() async throws {
        let (h, _, recorder) = try await connected { remote in
            remote.afterInputStateRead = {
                for _ in 0..<20 { remote.press(); remote.release() }
                remote.press()
            }
        }
        // 41 changes, 32 kept: the last one, a press, decides the state. Delivering 32 events takes more
        // turns of the main actor than `connected()` waits when other tests run alongside.
        await h.settle(400)
        #expect(h.remote.isButtonPressed == true)
        #expect(recorder.events.last == .buttonPressed)
    }

    @Test("Malformed Event values are ignored")
    func malformed() async throws {
        let (h, a, recorder) = try await connected()
        for bad in [Data(), Data([1, 1])] {
            h.central.inject(.valueUpdated(id: a.id, attribute: GATT.event, value: bad, receivedAt: .now))
        }
        await h.settle()
        #expect(recorder.events.isEmpty)
    }
}

/// Protocol 2.2 inputs: numbered records, true initial state.
@MainActor
@Suite("Protocol 2.2 inputs")
struct NumberedInputTests {
    private func connected() async throws -> (Harness, SimulatedRemote, EventRecorder) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events(maximumAge: nil, taps: .immediate))
        try await h.select(a)
        return (h, a, recorder)
    }

    private func inject(_ h: Harness, _ a: SimulatedRemote, _ record: InputEventRecord, raw: UInt8? = nil) {
        h.central.inject(.valueUpdated(id: a.id, attribute: GATT.inputEvents, value: record.data(rawKind: raw),
                                       receivedAt: h.world.clock.now))
    }

    @Test("Magnet, tap and double tap; the magnet state is known at connection")
    func allKinds() async throws {
        let (h, a, recorder) = try await connected()
        #expect(h.remote.isMagnetDetected == false)
        a.setMagnet(true)
        a.tap()
        a.notifyDoubleTap()
        a.setMagnet(false)
        await h.settle()
        #expect(recorder.events == [.magnetDetected, .tap, .doubleTap, .magnetRemoved])
        #expect(recorder.received.map { $0.sequence?.number } == [1, 2, 3, 4])
    }

    @Test("Records out of order or duplicated are ignored; a gap is counted on the next event")
    func outOfOrder() async throws {
        let (h, a, recorder) = try await connected()
        inject(h, a, InputEventRecord(kind: .tap, state: true, sequence: 3, bootID: a.bootID))
        inject(h, a, InputEventRecord(kind: .tap, state: true, sequence: 2, bootID: a.bootID))
        inject(h, a, InputEventRecord(kind: .tap, state: true, sequence: 3, bootID: a.bootID))
        inject(h, a, InputEventRecord(kind: .doubleTap, state: true, sequence: 4, bootID: a.bootID))
        await h.settle()
        #expect(recorder.events == [.tap, .doubleTap])
        #expect(recorder.received[0].sequence == XRCEventSequence(number: 3, missedBefore: 2))
        #expect(recorder.received[1].sequence == XRCEventSequence(number: 4, missedBefore: 0))
    }

    @Test("After a loss, a level reported again is delivered: its opposite change was lost")
    func levelAfterLoss() async throws {
        let (h, a, recorder) = try await connected()
        #expect(h.remote.isButtonPressed == false)
        // Press (1) lost; release (2) arrives.
        inject(h, a, InputEventRecord(kind: .button, state: false, sequence: 2, bootID: a.bootID))
        // Without a loss, a repeated level is not an event.
        inject(h, a, InputEventRecord(kind: .button, state: false, sequence: 3, bootID: a.bootID))
        await h.settle()
        #expect(recorder.events == [.buttonReleased])
        #expect(recorder.received[0].sequence == XRCEventSequence(number: 2, missedBefore: 1))
    }

    @Test("Records of an unknown kind are counted but not delivered")
    func unknownKind() async throws {
        let (h, a, recorder) = try await connected()
        inject(h, a, InputEventRecord(kind: nil, state: true, sequence: 1, bootID: a.bootID), raw: 9)
        inject(h, a, InputEventRecord(kind: .tap, state: true, sequence: 2, bootID: a.bootID))
        await h.settle()
        #expect(recorder.events == [.tap])
        #expect(recorder.received[0].sequence?.missedBefore == 0)
    }

    @Test("Records from another boot of the remote are ignored")
    func otherBoot() async throws {
        let (h, a, recorder) = try await connected()
        inject(h, a, InputEventRecord(kind: .tap, state: true, sequence: 1, bootID: a.bootID &+ 7))
        await h.settle()
        #expect(recorder.events.isEmpty)
    }

    @Test("After a restart, numbering starts again without replay or false trigger")
    func restart() async throws {
        let (h, a, recorder) = try await connected()
        for _ in 0..<5 { a.tap() }
        a.press()
        await h.settle()
        a.restart()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        a.tap()
        await h.settle()
        #expect(recorder.events == [.tap, .tap, .tap, .tap, .tap, .buttonPressed, .tap])
        #expect(recorder.received.last?.sequence == XRCEventSequence(number: 1, missedBefore: 0))
    }

    @Test("Records notified while preparing: newer ones are events, older ones are ignored")
    func pendingDuringPreparation() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.tap(); a.tap()   // sequence 2 before the connection
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events(maximumAge: nil, taps: .immediate))
        a.afterInputStateRead = {
            h.central.inject(.valueUpdated(id: a.id, attribute: GATT.inputEvents,
                                           value: InputEventRecord(kind: .tap, state: true, sequence: 2, bootID: a.bootID).data(),
                                           receivedAt: h.world.clock.now))
            a.notifyDoubleTap()   // sequence 3
        }
        try await h.select(a)
        #expect(recorder.events == [.doubleTap])
    }
}
