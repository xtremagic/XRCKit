import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

/// A characteristic made up for these tests, standing for a maintenance characteristic.
private let serviceAttribute = UUID(uuidString: "00000000-1111-2222-3333-555555555555")!

/// What a maintenance session allows, refuses or stops, as documented on `XRCMaintenanceSession`.
@MainActor
@Suite("Maintenance channel: rules")
struct MaintenanceRulesTests {
    private func connected(_ firmware: SimulatedFirmware = .legacy212) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: firmware)
        a.extraAttributes = [serviceAttribute]
        a.extraValues[serviceAttribute] = Data([0x2A])
        // Playbacks end after their duration, as on a remote.
        a.playbackEnd = .afterDuration
        let h = Harness(world: world)
        h.remote.identifyPulseInterval = .milliseconds(5)
        h.remote.identifyDisplayDuration = .milliseconds(30)
        try await h.select(a)
        return (h, a)
    }

    private func capture(_ operation: @escaping @MainActor () async throws -> Void) -> Task<XRCError?, Never> {
        Task { @MainActor () -> XRCError? in
            do { try await operation(); return nil } catch { return error as? XRCError ?? .communicationFailed("\(error)") }
        }
    }

    // MARK: Session

    @Test("The packet length is the connection's, from 20 to 512 bytes")
    func packetLength() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        #expect(try session.maximumWriteLength() == 182)
        a.maximumWriteLength = 244
        #expect(try session.maximumWriteLength() == 244)
        a.maximumWriteLength = 2000
        #expect(try session.maximumWriteLength() == 512)
        a.maximumWriteLength = 5
        #expect(try session.maximumWriteLength() == 20)
        session.end()
        #expect(throws: XRCError.notConnected) { try session.maximumWriteLength() }
    }

    @Test("A cancelled task sends nothing, and can't open a session")
    func cancelledTask() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        let before = h.central.writes.count
        let write = capture { try await session.write(Data([1]), to: serviceAttribute) }
        let read = capture { _ = try await session.read(serviceAttribute) }
        let subscribe = capture { _ = try await session.notifications(from: serviceAttribute) }
        write.cancel(); read.cancel(); subscribe.cancel()
        #expect(await write.value == .cancelled)
        #expect(await read.value == .cancelled)
        #expect(await subscribe.value == .cancelled)
        #expect(h.central.writes.count == before)
        #expect(h.central.notifying[a.id]?.contains(serviceAttribute) != true)
        // The session is still usable.
        try await session.write(Data([2]), to: serviceAttribute)
        session.end()
        let begin = capture { _ = try await h.remote.beginMaintenanceSession() }
        begin.cancel()
        #expect(await begin.value == .cancelled)
        #expect(!h.remote.isInMaintenance)
    }

    @Test("One session per remote, even through two XRCRemote objects of the process")
    func oneSessionPerRemote() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy212)
        let first = Harness(world: world)
        let second = Harness(world: world)
        try await first.select(a)
        try await second.select(a)
        #expect(a.connectionCount == 2)
        let session = try await first.remote.beginMaintenanceSession()
        await #expect(throws: XRCError.busy) { try await second.remote.beginMaintenanceSession() }
        await #expect(throws: XRCError.busy) { try await second.remote.vibrate() }
        session.end()
        try await second.remote.vibrate()
        let next = try await second.remote.beginMaintenanceSession()
        #expect(next.isOpen)
        await #expect(throws: XRCError.busy) { try await first.remote.beginMaintenanceSession() }
    }

    @Test("A motion stream waiting for another XRCRemote's session starts when that session ends")
    func motionWaitsForAnotherRemotesSession() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy212)
        let first = Harness(world: world)
        let second = Harness(world: world)
        try await first.select(a)
        try await second.select(a)
        let session = try await first.remote.beginMaintenanceSession()
        let readings = StreamRecorder(second.remote.motion.accelerations())
        await second.settle()
        #expect(second.remote.motion.accelerometerState == .waiting)
        #expect(!second.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(XRCMaintenanceSession.waitingMotionCount(on: a.id) == 1)
        session.end()
        await second.settle()
        #expect(second.remote.motion.accelerometerState == .on)
        #expect(second.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(XRCMaintenanceSession.waitingMotionCount(on: a.id) == 0)
        a.sendAcceleration(x: 0, y: 0, z: 1)
        await second.settle()
        #expect(readings.received.count == 1)
        // A new session of the first remote makes a new stream of the second wait again, and so on.
        let next = try await first.remote.beginMaintenanceSession()
        let rates = StreamRecorder(second.remote.motion.rotationRates())
        await second.settle()
        #expect(second.remote.motion.gyroscopeState == .waiting)
        next.end()
        await second.settle()
        #expect(second.remote.motion.gyroscopeState == .on)
        readings.cancel()
        rates.cancel()
    }

    @Test("Sessions on different remotes are independent")
    func independentRemotes() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy212)
        let b = world.add("XRC-0002", firmware: .legacy212)
        for remote in [a, b] { remote.extraAttributes = [serviceAttribute] }
        let ha = Harness(world: world, store: world.store(for: "a"))
        let hb = Harness(world: world, store: world.store(for: "b"))
        try await ha.select(a)
        try await hb.select(b)
        let sessionA = try await ha.remote.beginMaintenanceSession()
        // B accepts public commands and a session of its own.
        try await hb.remote.vibrate()
        let sessionB = try await hb.remote.beginMaintenanceSession()
        try await sessionB.write(Data([0xB]), to: serviceAttribute)
        try await sessionA.write(Data([0xA]), to: serviceAttribute)
        #expect(h(ha).writes.last { $0.attribute == serviceAttribute }?.data == Data([0xA]))
        #expect(h(hb).writes.last { $0.attribute == serviceAttribute }?.data == Data([0xB]))
        // Losing A ends only A's session.
        a.leaveRange()
        await ha.settle()
        #expect(!sessionA.isOpen)
        #expect(sessionB.isOpen)
        await #expect(throws: XRCError.busy) { try await hb.remote.vibrate() }
        sessionB.end()
    }

    private func h(_ harness: Harness) -> SimulatedCentral { harness.central }

    @Test("disconnect() ends the session, and so does Bluetooth turning off")
    func endsOnDisconnectAndBluetoothOff() async throws {
        let (h, _) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        h.remote.disconnect()
        #expect(!session.isOpen)
        h.remote.start()
        await h.settle()
        let next = try await h.remote.beginMaintenanceSession()
        h.world.setAvailability(.poweredOff)
        await h.settle()
        #expect(!next.isOpen)
        #expect(!h.remote.isInMaintenance)
    }

    // MARK: Normal operations during a session

    @Test("Events and their tap arbitration keep working during a session")
    func eventsDuringSession() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        let session = try await h.remote.beginMaintenanceSession()
        a.click()
        a.setMagnet(true)
        a.doubleTap()
        await h.advance(.milliseconds(400))
        #expect(recorder.events == [.buttonPressed, .buttonReleased, .magnetDetected, .doubleTap])
        session.end()
    }

    @Test("Motion streams keep their notifications during a session, and after it ends")
    func motionDuringSession() async throws {
        let (h, a) = try await connected()
        let readings = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        let session = try await h.remote.beginMaintenanceSession()
        a.sendAcceleration(x: 0, y: 0, z: 1)
        await h.settle()
        #expect(readings.received.count == 1)
        session.end()
        await h.settle()
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        a.sendAcceleration(x: 0, y: 1, z: 0)
        await h.settle()
        #expect(readings.received.count == 2)
        readings.cancel()
    }

    @Test("A playback started before the session goes on, and its end is still reported")
    func playbackGoesOn() async throws {
        let (h, _) = try await connected()
        try await h.remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(400)))
        #expect(h.remote.isVibrating)
        let session = try await h.remote.beginMaintenanceSession()
        await #expect(throws: XRCError.busy) { try await h.remote.vibrate() }
        await h.advance(.milliseconds(500))
        #expect(!h.remote.isVibrating)
        session.end()
        try await h.remote.vibrate()
    }

    // MARK: Haptic writes already sent

    private func opening(_ remote: XRCRemote) -> Task<Result<XRCMaintenanceSession, XRCError>, Never> {
        Task { @MainActor in
            do throws(XRCError) {
                return .success(try await remote.beginMaintenanceSession())
            } catch {
                return .failure(error)
            }
        }
    }

    @Test("Opening waits for a vibration already sent; the playback it started is reported when it returns")
    func openingWaitsForAVibrationBeingSent() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.freeHaptic]
        let vibration = capture { try await h.remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(400))) }
        await h.settle()
        #expect(a.heldWriteCount == 1)
        #expect(!h.remote.isVibrating)
        var returned = false
        let opening = opening(h.remote)
        let watcher = Task { @MainActor in _ = await opening.value; returned = true }
        await h.settle()
        // Open already: public commands are refused while the write is pending, and the session isn't returned.
        #expect(!returned)
        #expect(h.remote.isInMaintenance)
        await #expect(throws: XRCError.busy) { try await h.remote.showText(XRCScreenText("A")) }
        a.holdsWrites = []
        a.releaseHeldWrite()
        let session = try await opening.value.get()
        await watcher.value
        #expect(await vibration.value == nil)
        // The vibration the remote accepted is known before the caller gets the session.
        #expect(h.remote.isVibrating)
        #expect(session.isOpen)
        session.end()
    }

    @Test("A pattern whose sequence is being sent when a session opens never plays")
    func openingStopsAPatternAfterItsSequence() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.hapticSequence]
        let pattern = try XRCHapticPattern(effects: [.effect(.strongClick)])
        let play = capture { try await h.remote.haptics.play(pattern) }
        await h.settle()
        let opening = opening(h.remote)
        await h.settle()
        a.holdsWrites = []
        a.releaseHeldWrite()
        let session = try await opening.value.get()
        #expect(await play.value == .busy)
        #expect(!h.remote.isVibrating)
        #expect(h.central.writes.filter { $0.attribute == GATT.playHaptic }.isEmpty)
        #expect(h.central.writes.contains { $0.attribute == GATT.hapticSequence })
        session.end()
        try await h.remote.haptics.play(pattern)
    }

    @Test("Opening while a haptic write is pending: cancelled, or ended by the connection")
    func openingWhileAHapticWriteIsPendingCanFail() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.freeHaptic]
        let first = capture { try await h.remote.vibrate() }
        await h.settle()
        let cancelled = opening(h.remote)
        await h.settle()
        cancelled.cancel()
        #expect(await cancelled.value.failure == .cancelled)
        #expect(!h.remote.isInMaintenance)

        let lost = opening(h.remote)
        await h.settle()
        a.leaveRange()
        #expect(await lost.value.failure == .notConnected)
        #expect(await first.value == .notConnected)
        #expect(!h.remote.isInMaintenance)
        #expect(h.remote.haptics.waiterCount == 0)
    }

    @Test("identify() sends no pulse once a session opened during its name's write")
    func identifyStopsBeforeItsFirstPulse() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenText]
        let identify = capture { try await h.remote.identify() }
        await h.settle()
        #expect(a.heldWriteCount == 1)
        // Not a haptic write: the session opens at once.
        let session = try await h.remote.beginMaintenanceSession()
        a.holdsWrites = []
        a.releaseHeldWrite()
        #expect(await identify.value == .busy)
        #expect(h.central.writes.filter { $0.attribute == GATT.freeHaptic }.isEmpty)
        #expect(!h.remote.isVibrating)
        session.end()
    }

    @Test("A session stops an image transfer at its next packet; the next image starts with a reset")
    func imageTransferStopped() async throws {
        let (h, a) = try await connected()
        let image = XRCScreenImage { x, y in (x + y) % 3 == 0 }
        a.holdsWrites = [GATT.screenImage]
        let transfer = capture { try await h.remote.screen.show(image) }
        await h.settle()
        #expect(h.remote.screen.transfer != nil)
        let session = try await h.remote.beginMaintenanceSession()
        a.holdsWrites = []
        a.releaseHeldWrite()
        #expect(await transfer.value == .busy)
        #expect(a.imageWrites.map(\.count) == [0])
        #expect(h.remote.screen.transfer == nil)
        #expect(h.remote.screenImageBufferDirty.contains(a.id))
        session.end()
        try await h.run { try await h.remote.screen.show(image) }
        #expect(a.imageWrites.map(\.count) == [0, 0, 182, 182, 182, 182, 182, 114])
        #expect(a.drawnImages.last == image.bitmap)
    }

    @Test("A text waiting for its turn is refused when a session opens meanwhile")
    func waitingTextRefused() async throws {
        let (h, _) = try await connected()
        try await h.remote.showText((try XRCScreenText("A")))
        let waiting = capture { try await h.remote.showText((try XRCScreenText("B"))) }
        await h.settle()
        #expect(h.remote.screen.pending != nil)
        let session = try await h.remote.beginMaintenanceSession()
        await h.advance(.milliseconds(250))
        #expect(await waiting.value == .busy)
        #expect(h.remote.lastScreenText == (try XRCScreenText("A")))
        session.end()
        try await h.run { try await h.remote.showText((try XRCScreenText("C"))) }
    }

    @Test("identify() stops at its next pulse; its name stays until the next screen write")
    func identifyStopped() async throws {
        let (h, a) = try await connected()
        let identify = capture { try await h.remote.identify() }
        await h.settle()
        let pulsesBefore = h.central.writes.filter { $0.attribute == GATT.freeHaptic }.count
        #expect(pulsesBefore == 1)
        let session = try await h.remote.beginMaintenanceSession()
        await h.advance(.milliseconds(10))
        #expect(await identify.value == .busy)
        // The pulse ends (about 120 ms), then the clear is due: during the session.
        await h.advance(.milliseconds(200))
        #expect(h.central.writes.filter { $0.attribute == GATT.freeHaptic }.count == pulsesBefore)
        // The clear was due during the session: skipped, the name stays.
        #expect(h.central.writes.last { $0.attribute == GATT.screenText }?.data == ScreenTextCodec.plain(a.name))
        session.end()
        await h.advance(.seconds(1))
        #expect(h.central.writes.last { $0.attribute == GATT.screenText }?.data == ScreenTextCodec.plain(a.name))
    }

    @Test("Ending a session leaves the remote as it was: commands, events, no maintenance notifications")
    func backToNormal() async throws {
        let (h, a) = try await connected()
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        let session = try await h.remote.beginMaintenanceSession()
        _ = try await session.notifications(from: serviceAttribute)
        try await session.write(Data([9]), to: serviceAttribute)
        session.end()
        await h.settle()
        #expect(!h.remote.isInMaintenance)
        #expect(!h.central.isNotifying(serviceAttribute, on: a.id))
        try await h.remote.vibrate()
        await h.advance(.seconds(1))
        try await h.run { try await h.remote.showText((try XRCScreenText("OK"))) }
        a.click()
        await h.settle()
        #expect(recorder.events == [.buttonPressed, .buttonReleased])
    }

}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { error } else { nil }
    }
}
