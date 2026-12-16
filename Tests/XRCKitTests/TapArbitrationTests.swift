import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

/// The arbiter alone: reception times chosen by the test, no timer.
@Suite("Tap arbiter")
struct TapArbiterTests {
    private let start = ContinuousClock.now
    private let window = Duration.milliseconds(350)

    private func event(_ kind: XRCEvent.Kind, at ms: Int, sequence: XRCEventSequence? = nil) -> XRCEvent {
        XRCEvent(kind: kind, receivedAt: start + .milliseconds(ms), sequence: sequence)
    }

    private func kinds(_ deliveries: [TapArbiter.Delivery]) -> [XRCEvent.Kind] { deliveries.map(\.event.kind) }

    @Test("A tap is held for the window, then delivered; the hold is reported")
    func singleTap() {
        var arbiter = TapArbiter(window: window)
        #expect(arbiter.receive(event(.tap, at: 0)).isEmpty)
        #expect(arbiter.deadline == start + window)
        #expect(arbiter.expire(at: start + .milliseconds(349)).isEmpty)
        let released = arbiter.expire(at: start + window)
        #expect(kinds(released) == [.tap])
        #expect(released.first?.heldFor == window)
        #expect(released.first?.event.receivedAt == start)   // the reception time is kept
        #expect(arbiter.held == nil)
    }

    @Test("A double tap within the window replaces the tap and is delivered at once")
    func doubleTapReplacesTap() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0))
        let delivered = arbiter.receive(event(.doubleTap, at: 150))
        #expect(kinds(delivered) == [.doubleTap])
        #expect(delivered.first?.heldFor == .zero)
        #expect(arbiter.held == nil)
        #expect(arbiter.expire(at: start + .seconds(5)).isEmpty)
    }

    @Test("Window boundary: a double tap at the deadline replaces the tap, one just after doesn't")
    func boundary() {
        var atDeadline = TapArbiter(window: window)
        _ = atDeadline.receive(event(.tap, at: 0))
        #expect(kinds(atDeadline.receive(event(.doubleTap, at: 350))) == [.doubleTap])

        var late = TapArbiter(window: window)
        _ = late.receive(event(.tap, at: 0))
        let delivered = late.receive(event(.doubleTap, at: 351))
        #expect(kinds(delivered) == [.tap, .doubleTap])
        #expect(delivered.first?.heldFor == window)
    }

    @Test("A late timer changes nothing: the decision uses reception times")
    func lateTimer() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0))
        // The timer didn't fire (app busy); the double tap was received within the window.
        #expect(kinds(arbiter.receive(event(.doubleTap, at: 300))) == [.doubleTap])
    }

    @Test("Notifications delivered together (same reception time): one double tap")
    func grouped() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0))
        #expect(kinds(arbiter.receive(event(.doubleTap, at: 0))) == [.doubleTap])
    }

    @Test("A double tap with no tap held is delivered at once")
    func doubleTapAlone() {
        var arbiter = TapArbiter(window: window)
        #expect(kinds(arbiter.receive(event(.doubleTap, at: 0))) == [.doubleTap])
        #expect(arbiter.held == nil)
    }

    @Test("Two taps are never merged into a double tap: the first is released by the second")
    func twoTaps() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0))
        let first = arbiter.receive(event(.tap, at: 200))
        #expect(kinds(first) == [.tap])
        #expect(first.first?.event.receivedAt == start)
        #expect(first.first?.heldFor == .milliseconds(200))
        #expect(kinds(arbiter.expire(at: start + .milliseconds(550))) == [.tap])
    }

    @Test("Triple tap as 2.1.x reports it (tap, double tap, tap): a double tap, then a tap")
    func tripleTap() {
        var arbiter = TapArbiter(window: window)
        var delivered: [TapArbiter.Delivery] = []
        delivered += arbiter.receive(event(.tap, at: 0))
        delivered += arbiter.receive(event(.doubleTap, at: 150))
        delivered += arbiter.receive(event(.tap, at: 300))
        delivered += arbiter.expire(at: start + .milliseconds(650))
        #expect(kinds(delivered) == [.doubleTap, .tap])
    }

    @Test("Button and magnet events pass at once while a tap is held")
    func otherEventsNotDelayed() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0))
        #expect(kinds(arbiter.receive(event(.buttonPressed, at: 100))) == [.buttonPressed])
        #expect(kinds(arbiter.receive(event(.magnetDetected, at: 120))) == [.magnetDetected])
        #expect(arbiter.held != nil)
        #expect(kinds(arbiter.expire(at: start + window)) == [.tap])
    }

    @Test("A tap whose window ended is released before a later event, to keep the order")
    func overdueTapKeepsOrder() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0))
        #expect(kinds(arbiter.receive(event(.buttonPressed, at: 900))) == [.tap, .buttonPressed])
    }

    @Test("Reset drops the held tap")
    func reset() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0))
        arbiter.reset()
        #expect(arbiter.held == nil)
        #expect(arbiter.deadline == nil)
        #expect(arbiter.expire(at: start + .seconds(1)).isEmpty)
    }

    @Test("Remote that reports exclusive gestures: nothing is held")
    func exclusiveAtSource() {
        var arbiter = TapArbiter(window: window)
        #expect(kinds(arbiter.receive(event(.tap, at: 0), arbitrate: false)) == [.tap])
        #expect(arbiter.held == nil)
        #expect(kinds(arbiter.receive(event(.doubleTap, at: 400), arbitrate: false)) == [.doubleTap])
    }

    @Test("Events lost before a replaced tap are still counted, on the double tap")
    func lossCarried() {
        var arbiter = TapArbiter(window: window)
        _ = arbiter.receive(event(.tap, at: 0, sequence: XRCEventSequence(number: 7, missedBefore: 2)))
        let delivered = arbiter.receive(event(.doubleTap, at: 100, sequence: XRCEventSequence(number: 8, missedBefore: 0)))
        #expect(delivered.first?.event.sequence == XRCEventSequence(number: 8, missedBefore: 2))
    }

    @Test("The default window is 350 ms")
    func defaultWindow() {
        #expect(TapArbiter.defaultWindow == .milliseconds(350))
        #expect(TapArbiter().window == .milliseconds(350))
    }
}

/// Exclusive and immediate streams on simulated remotes, with a manual clock.
@MainActor
@Suite("Tap modes")
struct TapModeTests {
    private func connected(_ firmware: SimulatedFirmware = .legacy212) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC", firmware: firmware)
        let h = Harness(world: world)
        try await h.select(a)
        return (h, a)
    }

    @Test("Default stream: a double tap is delivered alone; the tap is delivered at the end of its window")
    func exclusiveByDefault() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        a.notifyDoubleTap()
        await h.settle()
        #expect(recorder.events == [.doubleTap])
        a.tap()
        await h.advance(.milliseconds(349))
        #expect(recorder.events == [.doubleTap])
        await h.advance(.milliseconds(6))   // the window, plus the timer grace
        #expect(recorder.events == [.doubleTap, .tap])
        #expect(h.remote.hub.heldTapCount == 0)
    }

    @Test("Immediate stream: taps and double taps as the remote reports them")
    func immediate() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events(taps: .immediate))
        await h.settle()
        a.tap()
        a.notifyDoubleTap()
        await h.settle()
        #expect(recorder.events == [.tap, .doubleTap])
    }

    @Test("Each stream has its own mode; one doesn't affect another")
    func independentObservers() async throws {
        let (h, a) = try await connected()
        let exclusive = EventRecorder(h.remote.events())
        let immediate = EventRecorder(h.remote.events(taps: .immediate))
        let other = EventRecorder(h.remote.events(maximumAge: nil, taps: .exclusive))
        await h.settle()
        a.tap()
        await h.settle()
        #expect(immediate.events == [.tap])
        #expect(exclusive.events.isEmpty)
        #expect(h.remote.hub.heldTapCount == 2)
        exclusive.cancel()   // one exclusive stream ends while its tap is held
        await h.settle()
        a.notifyDoubleTap()
        await h.settle()
        #expect(immediate.events == [.tap, .doubleTap])
        #expect(other.events == [.doubleTap])
        #expect(exclusive.events.isEmpty)
        #expect(h.remote.hub.subscriberCount == 2)
    }

    @Test("Two remotes: a tap held on one doesn't affect the other")
    func independentRemotes() async throws {
        let world = SimulatedWorld()
        let left = world.add("XRC-L", firmware: .legacy212)
        let right = world.add("XRC-R", firmware: .legacy212)
        let first = Harness(world: world)
        let second = Harness(world: world)
        try await first.select(left)
        try await second.select(right)
        let leftEvents = EventRecorder(first.remote.events())
        let rightEvents = EventRecorder(second.remote.events())
        await first.settle()
        left.tap()
        right.tap()
        right.notifyDoubleTap()
        await first.settle()
        #expect(leftEvents.events.isEmpty)
        #expect(rightEvents.events == [.doubleTap])
        await first.advance(.milliseconds(355))
        #expect(leftEvents.events == [.tap])
        #expect(rightEvents.events == [.doubleTap])
    }

    @Test("Button and magnet are never delayed by a held tap")
    func noDelayForOtherInputs() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        a.press()
        a.setMagnet(true)
        await h.settle()
        #expect(recorder.events == [.buttonPressed, .magnetDetected])
        await h.advance(.milliseconds(355))
        #expect(recorder.events == [.buttonPressed, .magnetDetected, .tap])
        #expect(recorder.received.last?.receivedAt == recorder.received.first?.receivedAt)   // reception time kept
    }

    @Test("Two single taps stay two taps")
    func twoTaps() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        await h.advance(.milliseconds(200))
        a.tap()
        await h.settle()
        #expect(recorder.events == [.tap])
        await h.advance(.milliseconds(355))
        #expect(recorder.events == [.tap, .tap])
    }

    @Test("Triple tap: a double tap, then a tap")
    func tripleTap() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        await h.advance(.milliseconds(150))
        a.notifyDoubleTap()
        await h.advance(.milliseconds(150))
        a.tap()
        await h.advance(.milliseconds(355))
        #expect(recorder.events == [.doubleTap, .tap])
    }

    @Test("A disconnection drops the held tap; nothing is replayed after reconnection")
    func disconnectionCancels() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        a.tap()
        await h.settle()
        #expect(h.remote.hub.heldTapCount == 1)
        a.leaveRange()
        await h.settle()
        #expect(h.remote.hub.heldTapCount == 0)
        await h.advance(.seconds(1))
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        await h.advance(.seconds(1))
        #expect(recorder.events.isEmpty)
        a.tap()
        await h.advance(.milliseconds(355))
        #expect(recorder.events == [.tap])
    }

    @Test("Forgetting the remote drops the held tap")
    func forgetCancels() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        a.tap()
        await h.settle()
        h.remote.forget()
        await h.advance(.seconds(1))
        #expect(recorder.events.isEmpty)
        #expect(h.remote.hub.heldTapCount == 0)
    }

    @Test("Ending a stream cancels its timer and releases it")
    func streamEndReleasesTimer() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        await h.settle()
        #expect(h.world.clock.sleeperCount == 1)
        recorder.cancel()
        await h.settle()
        #expect(h.world.clock.sleeperCount == 0)
        #expect(h.remote.hub.subscriberCount == 0)
        #expect(recorder.finished)
    }

    @Test("A remote released with a tap held: its streams end, the timer is cancelled, nothing leaks")
    func noLeak() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC", firmware: .legacy212)
        weak var weakRemote: XRCRemote?
        var recorder: EventRecorder?
        do {
            let h = Harness(world: world)
            try await h.select(a)
            recorder = EventRecorder(h.remote.events())
            await h.settle()
            a.tap()
            await h.settle()
            #expect(world.clock.sleeperCount == 1)
            weakRemote = h.remote
        }
        await world.settle()
        #expect(weakRemote == nil)
        #expect(world.clock.sleeperCount == 0)
        #expect(recorder?.finished == true)
        #expect(recorder?.events.isEmpty == true)
    }

    @Test("The hold isn't counted in the age; a further delay is")
    func ageExcludesHold() async throws {
        let (h, a) = try await connected()
        let strict = EventRecorder(h.remote.events(maximumAge: .milliseconds(100)))
        await h.settle()
        a.tap()
        await h.advance(.milliseconds(355))
        #expect(strict.events == [.tap])   // held 350 ms, still fresh

        // The app is suspended: the timer fires 2 s late. The default stream drops the tap; a stream that
        // keeps everything delivers it.
        let standard = EventRecorder(h.remote.events())
        let everything = EventRecorder(h.remote.events(maximumAge: nil))
        await h.settle()
        a.tap()
        await h.settle()
        h.world.clock.advance(by: .milliseconds(2355))
        await h.settle()
        #expect(standard.events.isEmpty)
        #expect(everything.events == [.tap])
    }

    @Test("Firmware that reports exclusive gestures (2.2, bit 12): taps are not held")
    func exclusiveCapability() async throws {
        let features = SimulatedFirmware.allFeatures | CapabilitiesRecord.exclusiveTaps
        let (h, a) = try await connected(.v22(features: features))
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        await h.settle()
        #expect(recorder.events == [.tap])
        #expect(h.remote.hub.heldTapCount == 0)
    }

    @Test("Protocol 2.2 without bit 12: taps are arbitrated as with 2.1.x")
    func v22Arbitrated() async throws {
        let (h, a) = try await connected(.v22())
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        a.notifyDoubleTap()
        await h.settle()
        #expect(recorder.events == [.doubleTap])
        #expect(recorder.received.first?.sequence?.number == 2)
    }

    @Test("A double tap received in time but still on its way isn't overtaken by the timer")
    func timerGrace() async {
        let clock = ManualClock()
        let hub = EventHub(clock: clock)
        let recorder = EventRecorder(hub.subscribe(maximumAge: nil, tapWindow: .milliseconds(350)))
        let world = SimulatedWorld()
        func settle() async { await world.settle() }
        let start = clock.now
        hub.yield(XRCEvent(kind: .tap, receivedAt: start))
        await settle()
        clock.advance(by: .milliseconds(352))   // past the deadline, within the grace
        await settle()
        #expect(recorder.events.isEmpty)
        hub.yield(XRCEvent(kind: .doubleTap, receivedAt: start + .milliseconds(350)))
        await settle()
        clock.advance(by: .milliseconds(10))
        await settle()
        #expect(recorder.events == [.doubleTap])
        #expect(clock.sleeperCount == 0)
    }

    @Test("The window can be adjusted for streams created afterwards")
    func adjustableWindow() async throws {
        let (h, a) = try await connected()
        h.remote.tapWindow = .milliseconds(200)
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.tap()
        await h.advance(.milliseconds(205))
        #expect(recorder.events == [.tap])
    }
}
