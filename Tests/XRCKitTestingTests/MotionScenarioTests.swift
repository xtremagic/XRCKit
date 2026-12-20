import Foundation
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Suite("Virtual remotes: motion")
struct MotionScenarioTests {
    @Test("Positions at rest give the orientation XRCKit reports", arguments: [
        XRCOrientation.Position.faceUp, .faceDown, .upright, .upsideDown, .leftSideUp, .rightSideUp,
    ])
    func positions(_ position: XRCOrientation.Position) async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let orientations = Recorder(remote.motion.orientationChanges())
        await simulator.settle()
        #expect(virtual.isStreamingAcceleration)
        virtual.startMotion(.position(position))
        await simulator.advance(by: .seconds(1))
        #expect(remote.motion.orientation?.position == position)
        #expect(remote.motion.orientation?.isStill == true)
        #expect(orientations.values.last?.position == position)
        orientations.cancel()
        virtual.stopMotion()
    }

    @Test("Like a real XRC's chip, a virtual remote reads +1 g on Z screen up and −1 g screen down", arguments: [
        (XRCOrientation.Position.faceUp, 1.0), (.faceDown, -1.0),
    ])
    func screenSideReadings(_ position: XRCOrientation.Position, z: Double) async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let samples = Recorder(remote.motion.accelerations())
        await simulator.settle()
        virtual.startMotion(.position(position))
        await simulator.advance(by: .seconds(1))
        let last = try #require(samples.values.last)
        #expect(abs(last.sensorValue.z - z) < 0.01)
        #expect(abs(last.value.z - z) < 0.01)
        #expect(remote.motion.orientation?.position == position)
        samples.cancel()
        virtual.stopMotion()
    }

    @Test("A tilt to the left: from face up to the left side, with the gyroscope turning")
    func tilt() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let orientations = Recorder(remote.motion.orientationChanges())
        let rates = Recorder(remote.motion.rotationRates())
        await simulator.settle()
        virtual.startMotion(.flat(for: .seconds(1)).then(.tilt(towards: .left, degrees: 90, over: .seconds(1))).then(.still(.rightSideUp, for: .seconds(1))))
        await simulator.advance(by: .seconds(3))
        // Rolled towards its left side, the remote has its right side up.
        #expect(orientations.values.map(\.position).contains(.faceUp))
        #expect(orientations.values.last?.position == .rightSideUp)
        #expect(rates.values.contains { abs($0.value.y) > 80 })
        orientations.cancel()
        rates.cancel()
    }

    @Test("After a scenario, the remote keeps sending its last reading until stopped")
    func lastReadingStays() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let readings = Recorder(remote.motion.accelerations())
        await simulator.settle()
        virtual.startMotion(.still(.upsideDown, for: .milliseconds(500)))
        #expect(virtual.isPlayingMotion)
        await simulator.advance(by: .seconds(1))
        #expect(!virtual.isPlayingMotion)
        let afterEnd = readings.values.count
        await simulator.advance(by: .seconds(1))
        // Still streaming, at about 20 per second, the last position.
        #expect(readings.values.count >= afterEnd + 18)
        #expect(remote.motion.orientation?.position == .upsideDown)
        virtual.stopMotion()
        await simulator.settle()
        let afterStop = readings.values.count
        await simulator.advance(by: .seconds(1))
        #expect(readings.values.count == afterStop)
        readings.cancel()
    }

    @Test("A progressive change from upright to upside down")
    func progressiveChange() async throws {
        let scenario = XRCMotionScenario.change(from: .upright, to: .upsideDown, over: .seconds(2))
        let start = scenario.reading(at: .zero).acceleration
        let middle = scenario.reading(at: .seconds(1)).acceleration
        let end = scenario.reading(at: .seconds(2)).acceleration
        #expect(abs(start.y - 1) < 1e-9)
        #expect(abs(middle.y) < 1e-9)
        #expect(abs(end.y + 1) < 1e-9)
        #expect(abs((middle.x * middle.x + middle.y * middle.y + middle.z * middle.z).squareRoot() - 1) < 1e-9)
    }

    @Test("Shakes and noise are reproducible from their seed")
    func seeded() {
        let times = stride(from: 0, through: 990, by: 10).map { Duration.milliseconds($0) }
        let a = XRCMotionScenario.shake(for: .seconds(1), seed: 42)
        let b = XRCMotionScenario.shake(for: .seconds(1), seed: 42)
        let c = XRCMotionScenario.shake(for: .seconds(1), seed: 43)
        #expect(times.map(a.reading(at:)) == times.map(b.reading(at:)))
        #expect(times.map(a.reading(at:)) != times.map(c.reading(at:)))
        let noisy = XRCMotionScenario.flat().noise(acceleration: 0.02, seed: 7)
        #expect(times.map(noisy.reading(at:)) == times.map(XRCMotionScenario.flat().noise(acceleration: 0.02, seed: 7).reading(at:)))
        #expect(times.allSatisfy { abs(noisy.reading(at: $0).acceleration.z - 1) <= 0.02 })
    }

    @Test("A shake isn't still; stillness comes back after it")
    func shakeThenStill() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let orientations = Recorder(remote.motion.orientationChanges())
        await simulator.settle()
        virtual.startMotion(.shake(for: .seconds(1), seed: 3).then(.still(.faceUp, for: .seconds(2))))
        await simulator.advance(by: ms(900))
        #expect(remote.motion.orientation?.isStill != true)
        await simulator.advance(by: .seconds(2))
        #expect(remote.motion.orientation?.isStill == true)
        #expect(remote.motion.orientation?.position == .faceUp)
        orientations.cancel()
    }

    @Test("Readings arrive at about 20 per second; none while firmware 2.1.2 vibrates")
    func rateAndVibration() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let samples = Recorder(remote.motion.accelerations())
        await simulator.settle()
        virtual.startMotion(.flat())
        await simulator.advance(by: .seconds(1))
        let perSecond = samples.values.count
        #expect((19...21).contains(perSecond))
        try await remote.vibrate(.long)
        let before = samples.values.count
        await simulator.advance(by: ms(600))
        #expect(samples.values.count == before)
        await simulator.advance(by: ms(400))
        #expect(samples.values.count > before)
        samples.cancel()
        virtual.stopMotion()
    }

    @Test("The sensors send nothing until an app asks, and stop when it no longer does")
    func onDemand() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        #expect(!virtual.isStreamingAcceleration && !virtual.isStreamingRotation)
        let samples = Recorder(remote.motion.rotationRates())
        await simulator.settle()
        #expect(virtual.isStreamingRotation)
        virtual.setRotationRate(XRCMotionVector(x: 0, y: 0, z: 90))
        await simulator.settle()
        #expect(samples.values.last.map { abs($0.value.z - 90) < 1e-3 } == true)
        samples.cancel()
        await simulator.advance(by: .seconds(1))
        #expect(!virtual.isStreamingRotation)
    }
}

@MainActor
@Suite("Virtual remotes: turns")
struct TurnScenarioTests {
    @Test("A quarter turn clockwise on a virtual remote is reported once; the sensors go off with the stream")
    func quarterTurn() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let turns = Recorder(remote.motion.turns())
        await simulator.settle()
        #expect(virtual.isStreamingAcceleration)
        #expect(remote.motion.gyroscopeState == .on)
        // Around +Z, face up: negative is clockwise seen from above.
        virtual.startMotion(.still(for: .seconds(1))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: -90, for: .seconds(1)))
            .then(.still(for: .seconds(2))))
        await simulator.advance(by: .seconds(4))
        #expect(turns.values.count == 1)
        #expect(turns.values.first?.direction == .clockwise)
        #expect(turns.values.first?.size == .quarter)
        turns.cancel()
        await simulator.advance(by: .milliseconds(200))
        #expect(remote.motion.gyroscopeState == .off)
        #expect(remote.motion.accelerometerState == .off)
        virtual.stopMotion()
    }
}
