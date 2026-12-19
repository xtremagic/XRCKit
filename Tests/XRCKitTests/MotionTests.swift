import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

/// Motion streams on simulated remotes: one Bluetooth subscription per sensor, on demand.
@MainActor
@Suite("Motion")
struct MotionTests {
    private func connected(_ firmware: SimulatedFirmware = .v22()) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: firmware)
        let h = Harness(world: world)
        try await h.select(a)
        return (h, a)
    }

    private func enables(_ h: Harness, _ attribute: UUID) -> Int { h.central.notificationChanges(attribute, enabled: true) }
    private func disables(_ h: Harness, _ attribute: UUID) -> Int { h.central.notificationChanges(attribute, enabled: false) }

    @Test("Nothing is measured until a stream asks")
    func offByDefault() async throws {
        let (h, a) = try await connected()
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.notificationRequests.allSatisfy { $0.attribute != GATT.accelerometer && $0.attribute != GATT.gyroscope })
        #expect(h.remote.motion.accelerometerState == .off)
        #expect(h.remote.motion.gyroscopeState == .off)
        a.rest(.faceUp)
        await h.settle()
        #expect(h.remote.motion.acceleration == nil)
        #expect(h.remote.motion.orientation == nil)
    }

    @Test("One subscription for several streams, turned off after the last one")
    func sharedSubscription() async throws {
        let (h, a) = try await connected()
        let first = StreamRecorder(h.remote.motion.accelerations())
        let second = StreamRecorder(h.remote.motion.accelerations())
        let changes = StreamRecorder(h.remote.motion.orientationChanges())
        await h.settle()
        #expect(enables(h, GATT.accelerometer) == 1)
        #expect(enables(h, GATT.gyroscope) == 0)
        #expect(h.remote.motion.accelerometerState == .on)

        a.sendAcceleration(x: 0.25, y: -0.5, z: 0.75)
        await h.settle()
        let sample = try #require(first.received.last)
        #expect(sample.value == XRCMotionVector(x: 0.25, y: -0.5, z: 0.75))
        #expect(sample.sensorValue == XRCMotionVector(x: 0.25, y: -0.5, z: 0.75))   // the chip's axes are the remote's
        #expect(second.received == first.received)
        #expect(h.remote.motion.acceleration == sample)

        first.cancel()
        changes.cancel()
        await h.settle()
        #expect(disables(h, GATT.accelerometer) == 0)
        #expect(h.remote.motion.accelerometerState == .on)
        second.cancel()
        await h.settle()
        #expect(disables(h, GATT.accelerometer) == 1)
        #expect(!h.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(h.remote.motion.accelerometerState == .off)
        #expect(h.remote.motion.acceleration == nil)
        #expect(h.remote.motion.orientation == nil)
        #expect(h.remote.motion.accelerometerRate == nil)
        #expect(first.finished && second.finished && changes.finished)
    }

    @Test("A stream started and ended at once leaves the sensor off")
    func quickToggle() async throws {
        let (h, a) = try await connected()
        for _ in 0..<5 {
            let stream = StreamRecorder(h.remote.motion.rotationRates())
            await Task.yield()
            stream.cancel()
        }
        await h.settle()
        #expect(!h.central.isNotifying(GATT.gyroscope, on: a.id))
        #expect(h.remote.motion.gyroscopeState == .off)
        #expect(enables(h, GATT.gyroscope) == disables(h, GATT.gyroscope))
    }

    @Test("Each sensor is subscribed only for its own streams")
    func independentSensors() async throws {
        let (h, a) = try await connected()
        let rates = StreamRecorder(h.remote.motion.rotationRates())
        await h.settle()
        #expect(enables(h, GATT.gyroscope) == 1)
        #expect(enables(h, GATT.accelerometer) == 0)
        a.sendRotationRate(x: 10, y: -20, z: 30)
        a.rest(.faceUp)   // not subscribed: not delivered by Bluetooth
        await h.settle()
        #expect(rates.received.map(\.value) == [XRCMotionVector(x: 10, y: -20, z: 30)])
        #expect(rates.received.first?.sensorValue == XRCMotionVector(x: 10, y: -20, z: 30))
        #expect(h.remote.motion.rotationRate?.value.z == 30)
        #expect(h.remote.motion.acceleration == nil)
        rates.cancel()
    }

    @Test("Orientation changes: the current one first, then only changes of position or stillness")
    func orientationChanges() async throws {
        let (h, a) = try await connected()
        h.remote.motion.orientationSettings.minimumDuration = .zero
        let changes = StreamRecorder(h.remote.motion.orientationChanges())
        await h.settle()
        for _ in 0..<3 {
            a.rest(.faceUp)
            await h.advance(.milliseconds(50))
        }
        #expect(changes.received.map(\.position) == [.faceUp])
        #expect(h.remote.motion.orientation?.position == .faceUp)
        for _ in 0..<6 {
            a.rest(.faceUp)
            await h.advance(.milliseconds(50))
        }
        #expect(changes.received.map(\.isStill) == [false, true])
        for _ in 0..<6 {
            a.rest(.leftSideUp)
            await h.advance(.milliseconds(50))
        }
        #expect(changes.received.map(\.position).last == .leftSideUp)

        // A late stream starts with the current orientation.
        let late = StreamRecorder(h.remote.motion.orientationChanges())
        await h.settle()
        #expect(late.received.map(\.position) == [.leftSideUp])
        #expect(enables(h, GATT.accelerometer) == 1)
        changes.cancel()
        late.cancel()
    }

    @Test("Disconnection: no values, streams kept; reconnection subscribes again")
    func reconnection() async throws {
        let (h, a) = try await connected()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        a.rest(.faceUp)
        await h.advance(.milliseconds(50))
        a.rest(.faceUp)
        await h.advance(.milliseconds(50))
        #expect(samples.received.count == 2)
        #expect(h.remote.motion.accelerometerRate != nil)

        a.leaveRange()
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .waiting)
        #expect(h.remote.motion.acceleration == nil)
        #expect(h.remote.motion.orientation == nil)
        #expect(h.remote.motion.accelerometerRate == nil)
        #expect(!samples.finished)

        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(enables(h, GATT.accelerometer) == 2)
        a.rest(.faceDown)
        await h.settle()
        #expect(samples.received.count == 3)
        #expect(h.remote.motion.acceleration?.value.z == -1)
        samples.cancel()
    }

    @Test("A stream started before the connection waits for it")
    func beforeConnection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .waiting)
        try await h.select(a)
        #expect(h.remote.motion.accelerometerState == .on)
        a.rest(.upright)
        await h.settle()
        #expect(samples.received.count == 1)
        samples.cancel()
    }

    @Test("A connection ending while subscribing is handled; the next one subscribes")
    func endedWhileSubscribing() async throws {
        let (h, a) = try await connected()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await Task.yield()
        a.leaveRange()
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .waiting)
        a.returnToRange()
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        samples.cancel()
    }

    @Test("Firmware 2.1.2 and protocol 2.2 both stream; a sensor the remote lacks is unsupported",
          arguments: [SimulatedFirmware.legacy212, .legacy(version: nil), .v22()])
    func firmwareCompatibility(_ firmware: SimulatedFirmware) async throws {
        let (h, a) = try await connected(firmware)
        let accelerations = StreamRecorder(h.remote.motion.accelerations())
        let rates = StreamRecorder(h.remote.motion.rotationRates())
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(h.remote.motion.gyroscopeState == .on)
        a.rest(.faceUp)
        a.sendRotationRate(x: 1, y: 2, z: 3)
        await h.settle()
        #expect(accelerations.received.count == 1)
        #expect(rates.received.count == 1)
        accelerations.cancel()
        rates.cancel()
    }

    @Test("A sensor the remote doesn't declare, or an unknown firmware, is unsupported and never subscribed")
    func unsupported() async throws {
        let noGyroscope = SimulatedFirmware.allFeatures & ~CapabilitiesRecord.gyroscope
        let (h, _) = try await connected(.v22(features: noGyroscope))
        let rates = StreamRecorder(h.remote.motion.rotationRates())
        let accelerations = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.remote.motion.gyroscopeState == .unsupported)
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(enables(h, GATT.gyroscope) == 0)
        rates.cancel()
        accelerations.cancel()
        await h.settle()
        #expect(h.remote.motion.gyroscopeState == .off)

        let world = SimulatedWorld()
        let unknown = world.add("Other", firmware: .unknown)
        let other = Harness(world: world)
        try await other.select(unknown)
        let samples = StreamRecorder(other.remote.motion.accelerations())
        await other.settle()
        #expect(other.remote.motion.accelerometerState == .unsupported)
        samples.cancel()
    }

    @Test("Invalid or incomplete readings are ignored; the next valid one is delivered")
    func invalidReadings() async throws {
        let (h, a) = try await connected()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        a.send(Data([1, 2, 3]), from: GATT.accelerometer)
        a.send(Data(), from: GATT.accelerometer)
        a.send(Data(repeating: 0, count: 16), from: GATT.accelerometer)
        a.send(Data([0, 0, 0xC0, 0x7F]) + Data(repeating: 0, count: 8), from: GATT.accelerometer)   // NaN
        a.send(Data([0, 0, 0x80, 0x7F]) + Data(repeating: 0, count: 8), from: GATT.accelerometer)   // infinity
        await h.settle()
        #expect(samples.received.isEmpty)
        #expect(h.remote.motion.invalidReadings == 5)
        #expect(h.remote.motion.acceleration == nil)
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.count == 1)
        samples.cancel()
    }

    @Test("Readings nobody asked for are ignored")
    func strayReadings() async throws {
        let (h, a) = try await connected()
        h.central.inject(.valueUpdated(id: a.id, attribute: GATT.accelerometer,
                                       value: MotionCodec.encode(XRCMotionVector(x: 0, y: 0, z: -1)), receivedAt: .now))
        await h.settle()
        #expect(h.remote.motion.acceleration == nil)
        #expect(h.remote.motion.invalidReadings == 0)
    }

    @Test("A refused subscription is reported, not retried in a loop; a new stream tries again")
    func failure() async throws {
        let (h, a) = try await connected()
        a.notificationErrors[GATT.accelerometer] = .communicationFailed("simulated")
        let first = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .failed(.communicationFailed("simulated")))
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .failed(.communicationFailed("simulated")))
        a.notificationErrors = [:]
        let second = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(enables(h, GATT.accelerometer) == 1)
        first.cancel()
        second.cancel()
    }

    @Test("Buttons, magnet and taps are unaffected by motion streams, and readings make no events")
    func independentFromInputs() async throws {
        let (h, a) = try await connected()
        let events = EventRecorder(h.remote.events(taps: .immediate))
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        a.rest(.faceUp)
        a.press()
        a.rest(.faceUp)
        a.setMagnet(true)
        a.tap()
        a.rest(.faceDown)
        await h.settle()
        #expect(events.events == [.buttonPressed, .magnetDetected, .tap])
        #expect(h.remote.isButtonPressed == true)
        #expect(h.remote.isMagnetDetected == true)
        #expect(samples.received.count == 3)
        samples.cancel()
        events.cancel()
    }

    @Test("A maintenance session ending doesn't turn off a sensor that motion streams use")
    func maintenance() async throws {
        let (h, a) = try await connected()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        let session = try await h.remote.beginMaintenanceSession()
        _ = try await session.notifications(from: GATT.accelerometer)
        session.end()
        await h.settle()
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.count == 1)
        samples.cancel()
    }

    @Test("A stream started as a maintenance session ends waits for the session's notifications to go off")
    func streamAfterMaintenanceEnd() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        _ = try await session.notifications(from: GATT.accelerometer)
        session.end()
        // In the same turn: the session's teardown hasn't run yet.
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(h.remote.motion.accelerometerState == .on)
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.count == 1)
        samples.cancel()
    }

    @Test("A motion stream ending doesn't silence an open maintenance session; the session's end does")
    func maintenanceKeepsItsNotifications() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        let raw = StreamRecorder(try await session.notifications(from: GATT.accelerometer))
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        samples.cancel()
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .off)
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        a.rest(.faceUp)
        await h.settle()
        #expect(raw.received.count == 1)
        session.end()
        await h.settle()
        #expect(!h.central.isNotifying(GATT.accelerometer, on: a.id))

        // Motion asks again later: subscribed again.
        let again = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        again.cancel()
    }

    @Test("A stream running before a maintenance session keeps its notifications during it")
    func runningDuringMaintenance() async throws {
        let (h, a) = try await connected()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        let session = try await h.remote.beginMaintenanceSession()
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(disables(h, GATT.accelerometer) == 0)
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.count == 1)
        session.end()
        samples.cancel()
    }

    @Test("A stream started during a maintenance session waits: nothing is turned on under the session")
    func waitsDuringMaintenance() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        let turns = StreamRecorder(h.remote.motion.turns())
        await h.settle()
        #expect(enables(h, GATT.accelerometer) == 0)
        #expect(enables(h, GATT.gyroscope) == 0)
        #expect(!h.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(h.remote.motion.accelerometerState == .waiting)
        #expect(h.remote.motion.gyroscopeState == .waiting)
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.isEmpty)
        #expect(h.remote.motion.acceleration == nil)
        // A stream that ends during the session leaves nothing to turn on.
        turns.cancel()
        await h.settle()
        #expect(h.remote.motion.gyroscopeState == .off)
        session.end()
        await h.settle()
        #expect(enables(h, GATT.gyroscope) == 0)
        samples.cancel()
    }

    @Test("A stream asked for just before a session opens doesn't turn its sensor on under it")
    func startRacingASessionWaits() async throws {
        let (h, a) = try await connected()
        // Same main-actor turn: the stream's request is decided before the session opens.
        let samples = StreamRecorder(h.remote.motion.accelerations())
        let session = try await h.remote.beginMaintenanceSession()
        await h.settle()
        #expect(enables(h, GATT.accelerometer) == 0)
        #expect(!h.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(h.remote.motion.accelerometerState == .waiting)
        session.end()
        await h.settle()
        #expect(enables(h, GATT.accelerometer) == 1)
        #expect(h.remote.motion.accelerometerState == .on)
        samples.cancel()
    }

    @Test("A stream that waited turns its sensor on when the session ends",
          arguments: [false, true])
    func startsAfterMaintenance(released: Bool) async throws {
        let (h, a) = try await connected()
        var session: XRCMaintenanceSession? = try await h.remote.beginMaintenanceSession()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        let rates = StreamRecorder(h.remote.motion.rotationRates())
        await h.settle()
        #expect(session?.isOpen == true)
        #expect(h.remote.motion.accelerometerState == .waiting)
        if released { session = nil } else { session?.end() }
        await h.settle()
        #expect(!h.remote.isInMaintenance)
        #expect(enables(h, GATT.accelerometer) == 1)
        #expect(enables(h, GATT.gyroscope) == 1)
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(h.remote.motion.gyroscopeState == .on)
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.count == 1)
        samples.cancel()
        rates.cancel()
    }

    @Test("A stream that waited for a session lost with the connection starts at the reconnection")
    func startsAfterReconnectionDuringMaintenance() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .waiting)
        a.leaveRange()
        await h.settle()
        #expect(!session.isOpen)
        #expect(h.remote.motion.accelerometerState == .waiting)
        #expect(enables(h, GATT.accelerometer) == 0)
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(enables(h, GATT.accelerometer) == 1)
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.count == 1)
        samples.cancel()
    }

    @Test("A stream started during a session that turned its sensor on shares it at once, and keeps it after")
    func sharesMaintenanceNotifications() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        _ = try await session.notifications(from: GATT.accelerometer)
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        #expect(h.remote.motion.accelerometerState == .on)
        #expect(enables(h, GATT.accelerometer) == 1)
        a.rest(.faceUp)
        await h.settle()
        #expect(samples.received.count == 1)
        session.end()
        await h.settle()
        #expect(disables(h, GATT.accelerometer) == 0)
        #expect(h.central.isNotifying(GATT.accelerometer, on: a.id))
        #expect(h.remote.motion.accelerometerState == .on)
        samples.cancel()
    }

    @Test("Changing the orientation settings doesn't report the same orientation again")
    func settingsChange() async throws {
        let (h, a) = try await connected()
        let changes = StreamRecorder(h.remote.motion.orientationChanges())
        await h.settle()
        for _ in 0..<12 {
            a.rest(.faceDown)
            await h.advance(.milliseconds(50))
        }
        #expect(changes.received.map(\.position).last == .faceDown)
        #expect(changes.received.last?.isStill == true)
        let count = changes.received.count
        h.remote.motion.orientationSettings.enterAngle = 25
        h.remote.motion.orientationSettings.minimumDuration = .milliseconds(100)
        for _ in 0..<12 {
            a.rest(.faceDown)
            await h.advance(.milliseconds(50))
        }
        #expect(changes.received.count == count)
        changes.cancel()
    }

    @Test("Streams end when the motion object is released")
    func releasedEndsStreams() async {
        var motion: XRCMotion? = XRCMotion()
        let samples = StreamRecorder(motion!.accelerations())
        let changes = StreamRecorder(motion!.orientationChanges())
        let rates = StreamRecorder(motion!.rotationRates())
        motion = nil
        for _ in 0..<40 { await Task.yield() }
        #expect(motion == nil)
        #expect(samples.finished && changes.finished && rates.finished)
    }

    @Test("Rate: readings received per second")
    func rate() async throws {
        let (h, a) = try await connected()
        let samples = StreamRecorder(h.remote.motion.accelerations())
        await h.settle()
        for _ in 0..<21 {
            a.rest(.faceUp)
            await h.advance(.milliseconds(50))
        }
        #expect(abs((h.remote.motion.accelerometerRate ?? 0) - 20) < 0.01)
        samples.cancel()
    }

    @Test("A slow consumer keeps only the most recent readings")
    func boundedBuffer() async throws {
        let (h, a) = try await connected()
        let stream = h.remote.motion.accelerations()
        await h.settle()
        for index in 0..<100 { a.sendAcceleration(x: Double(index), y: 0, z: 0) }
        await h.settle()
        var iterator = stream.makeAsyncIterator()
        let first = await iterator.next()
        #expect(first?.value.x == Double(100 - XRCMotion.sampleBuffer))
    }
}
