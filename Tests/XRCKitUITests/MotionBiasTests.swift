#if os(iOS)
import Foundation
import simd
import Testing
@testable import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The gyroscope's offset across a restart of the accelerometer alone: kept while the gyroscope runs on, on the
/// same connection, without a gap in its readings, so the figure is ready at the accelerometer's first reading
/// without a new calibration; measured again after a disconnection, another remote, a gap in the gyroscope's
/// readings, the gyroscope's own stop, or both sensors suspended. On XRCKit's real engine with virtual remotes and
/// a manual clock; the estimator's rule is also checked on its own.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MotionBiasTests {
    @MainActor struct Bench {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let remote: XRCRemote
        let clock: XRCVirtualClock
        let log: EventLog
        let monitor: MotionMonitor

        var status: MotionMonitor.Readout.Status? { monitor.display.status }
        var keptOffsetLogged: Bool { log.entries.contains { $0.title == "Gyroscope offset kept" } }
    }

    private func bench() async throws -> Bench {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let clock = try #require(simulator.virtualClock)
        let log = EventLog(capacity: 500)
        let monitor = MotionMonitor(remote: remote, log: log, clock: clock)
        monitor.isActive = true
        await simulator.settle()
        return Bench(simulator: simulator, virtual: virtual, remote: remote, clock: clock, log: log, monitor: monitor)
    }

    /// A MEMS gyroscope typically reads a few degrees per second at rest.
    private static let offset = XRCMotionVector(x: 1.5, y: -2.0, z: 6.0)
    private static let otherOffset = XRCMotionVector(x: -3.0, y: 4.0, z: -1.0)

    /// `scenario` as read by a gyroscope with `offset`.
    private static func withOffset(_ scenario: XRCMotionScenario, _ offset: XRCMotionVector = offset) -> XRCMotionScenario {
        XRCMotionScenario(duration: scenario.duration) { time in
            var reading = scenario.reading(at: time)
            let rate = reading.rotationRate
            reading.rotationRate = XRCMotionVector(x: rate.x + offset.x, y: rate.y + offset.y, z: rate.z + offset.z)
            return reading
        }
    }

    private static func rest(_ offset: XRCMotionVector = offset, seed: UInt64 = 3) -> XRCMotionScenario {
        withOffset(XRCMotionScenario.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: seed), offset)
    }

    private static let handHeld = withOffset(XRCMotionScenario.flat().noise(acceleration: 0.01, rotationRate: 3, seed: 4))

    /// Both sensors on, calibrated at rest; returns the offset measured.
    private func calibrated(_ b: Bench) async throws -> SIMD3<Double> {
        b.virtual.startMotion(Self.rest())
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.advance(by: .seconds(2))
        #expect(b.status == nil)
        return try #require(b.monitor.gyroscopeOffset)
    }

    /// Statuses shown, in 25 ms steps, for `duration`.
    private func statuses(_ b: Bench, for duration: Duration) async -> [MotionMonitor.Readout.Status?] {
        var shown: [MotionMonitor.Readout.Status?] = [b.status]
        let end = b.clock.now + duration
        while b.clock.now < end {
            await b.simulator.advance(by: .milliseconds(25))
            if b.status != shown.last { shown.append(b.status) }
        }
        return shown
    }

    private func isCalibrating(_ status: MotionMonitor.Readout.Status?) -> Bool {
        if case .calibrating = status { true } else { false }
    }

    // MARK: Kept

    @Test func onlyTheAccelerometerRestartingKeepsTheOffset() async throws {
        let b = try await bench()
        let offset = try await calibrated(b)
        #expect(abs(offset.z - Self.offset.z) < 0.3, "the remote's offset: \(offset)")

        b.monitor.isAccelerometerOn = false
        await b.simulator.advance(by: .milliseconds(500))
        #expect(b.monitor.attitude == nil, "no figure without the accelerometer")
        #expect(b.monitor.gyroscopeOffset == offset, "the gyroscope ran on: its offset stays")

        b.monitor.isAccelerometerOn = true
        #expect(b.status == .initializing)
        let start = b.clock.now
        var ready: ContinuousClock.Instant?
        var shown: [MotionMonitor.Readout.Status?] = [b.status]
        while b.clock.now < start + .seconds(2) {
            await b.simulator.advance(by: .milliseconds(25))
            if b.status != shown.last { shown.append(b.status) }
            if ready == nil, b.monitor.attitude != nil { ready = b.clock.now }
        }
        #expect(shown == [.initializing, nil], "ready at the first reading, never Calibrating…: \(shown)")
        #expect(try #require(ready) - start <= .milliseconds(60))
        #expect(b.monitor.display.figure == .init(followsTurns: true, isCalibrated: true))
        #expect(b.keptOffsetLogged)
        let kept = try #require(b.monitor.gyroscopeOffset)
        #expect(simd_length(kept - offset) < 0.1, "the same offset, refined at rest only: \(kept) against \(offset)")
        b.virtual.stopMotion()
    }

    @Test func theFigureStartsAgainFromGravityWithoutFictitiousRotation() async throws {
        let b = try await bench()
        _ = try await calibrated(b)
        b.monitor.isAccelerometerOn = false
        // Turned flat by 90° meanwhile: nothing measures it for the figure, which starts again from gravity.
        b.virtual.startMotion(Self.withOffset(XRCMotionScenario.rotation(
            around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 90, for: .seconds(1)).then(.flat())))
        await b.simulator.advance(by: .milliseconds(1500))
        b.monitor.isAccelerometerOn = true
        await b.simulator.advance(by: .milliseconds(100))
        let first = try #require(b.monitor.attitude)
        #expect(first.turned == 0, "the heading is the reference again")
        #expect(first.isCalibrated && first.followsTurns)

        // At rest with a 6 °/s offset: the figure stays put.
        await b.simulator.advance(by: .seconds(5))
        let still = try #require(b.monitor.attitude)
        // Without the offset, 6 °/s would turn it by about 5° before rest is recognized.
        #expect(abs(still.turned) < 0.5, "no drift at rest: \(still.turned)°")
        #expect(still.angle(to: first) < 0.5, "no rotation: \(still.angle(to: first))°")
        b.virtual.stopMotion()
    }

    /// A quarter turn right after the restart, with a 6 °/s offset: measured as well as after a
    /// fresh calibration.
    @Test func aTurnAfterTheRestartIsMeasuredAsAfterAFreshCalibration() async throws {
        let quarterTurn = Self.withOffset(XRCMotionScenario.flat(for: .milliseconds(200))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 90, for: .seconds(1)))
            .then(.flat()))

        // Kept: the accelerometer restarts, then the remote turns at once.
        let kept = try await bench()
        _ = try await calibrated(kept)
        kept.monitor.isAccelerometerOn = false
        await kept.simulator.advance(by: .milliseconds(300))
        kept.monitor.isAccelerometerOn = true
        kept.virtual.startMotion(quarterTurn)
        await kept.simulator.advance(by: .seconds(3))
        let keptTurned = try #require(kept.monitor.attitude?.turned)
        #expect(kept.keptOffsetLogged)

        // Fresh: both sensors start, the remote is calibrated at rest, then turns.
        let fresh = try await bench()
        _ = try await calibrated(fresh)
        fresh.virtual.startMotion(quarterTurn)
        await fresh.simulator.advance(by: .seconds(3))
        let freshTurned = try #require(fresh.monitor.attitude?.turned)

        // The scenario's rate jumps from 0 to 90 °/s and back: at 20 readings per second the trapezoid rule
        // counts half a step at each end (about 4.5°), with a fresh calibration as well (see
        // RemoteAttitudeEstimatorTests). Without the offset, 6 °/s over 3 s would add about 18°.
        #expect(abs(keptTurned - 90) < 5, "kept offset: \(keptTurned)°")
        #expect(abs(freshTurned - 90) < 5, "fresh calibration: \(freshTurned)°")
        #expect(abs(keptTurned - freshTurned) < 0.1, "\(keptTurned)° against \(freshTurned)°")
        kept.virtual.stopMotion()
        fresh.virtual.stopMotion()
    }

    @Test func anUncalibratedGyroscopeIsntTakenForCalibrated() async throws {
        let b = try await bench()
        b.virtual.startMotion(Self.handHeld)
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.advance(by: .seconds(1))
        #expect(b.monitor.gyroscopeOffset == nil)
        b.monitor.isAccelerometerOn = false
        await b.simulator.advance(by: .milliseconds(300))
        b.monitor.isAccelerometerOn = true
        await b.simulator.advance(by: .milliseconds(200))
        #expect(isCalibrating(b.status))
        #expect(!b.keptOffsetLogged)
        b.virtual.stopMotion()
    }

    // MARK: Measured again

    @Test func aDisconnectionForgetsTheOffset() async throws {
        let b = try await bench()
        _ = try await calibrated(b)
        b.monitor.isAccelerometerOn = false
        await b.simulator.advance(by: .milliseconds(200))

        b.virtual.leaveRange()
        await b.simulator.settle()
        #expect(b.remote.motion.gyroscopeState == .waiting)
        b.virtual.returnToRange()
        for _ in 0..<200 where b.remote.motion.gyroscopeState != .on { await b.simulator.advance(by: .milliseconds(50)) }
        #expect(b.remote.connectionState == .connected && b.remote.motion.gyroscopeState == .on)
        await b.simulator.advance(by: .milliseconds(200))

        b.monitor.isAccelerometerOn = true
        let shown = await statuses(b, for: .seconds(2))
        #expect(shown.contains(where: isCalibrating), "measured again: \(shown)")
        #expect(!b.keptOffsetLogged)
        #expect(b.status == nil && b.monitor.gyroscopeOffset != nil)
        b.virtual.stopMotion()
    }

    /// Both sensors on, the connection lost for much less than the estimator's 2 s: the figure starts again from
    /// gravity and the offset is measured again at the first reading of the new connection.
    @Test func aShortDisconnectionWithBothSensorsOnMeasuresTheOffsetAgain() async throws {
        let b = try await bench()
        _ = try await calibrated(b)
        b.virtual.leaveRange()
        await b.simulator.settle()
        #expect(b.remote.motion.gyroscopeState == .waiting)
        b.virtual.returnToRange()
        var away = Duration.zero
        while b.remote.motion.accelerometerState != .on, away < .seconds(10) {
            await b.simulator.advance(by: .milliseconds(25))
            away += .milliseconds(25)
        }
        #expect(b.remote.motion.accelerometerState == .on)
        let shown = await statuses(b, for: .seconds(2))
        #expect(shown.contains(where: isCalibrating), "measured again after \(away) away: \(shown)")
        #expect(b.log.entries.contains { $0.title == "Motion restarted" })
        #expect(b.status == nil && b.monitor.gyroscopeOffset != nil)
        #expect(b.monitor.attitude?.isCalibrated == true)
        b.virtual.stopMotion()
    }

    @Test func anotherRemoteForgetsTheOffset() async throws {
        let b = try await bench()
        let first = try await calibrated(b)
        b.monitor.isAccelerometerOn = false
        await b.simulator.advance(by: .milliseconds(200))

        let other = b.simulator.addRemote(name: "XRC", firmware: .v2_1_2)
        other.startMotion(Self.rest(Self.otherOffset, seed: 9))
        try await b.simulator.connect(b.remote, to: other)
        for _ in 0..<200 where b.remote.motion.gyroscopeState != .on { await b.simulator.advance(by: .milliseconds(50)) }
        #expect(b.remote.selection?.id == other.id && b.remote.motion.gyroscopeState == .on)
        await b.simulator.advance(by: .milliseconds(200))

        b.monitor.isAccelerometerOn = true
        let shown = await statuses(b, for: .seconds(2))
        #expect(shown.contains(where: isCalibrating), "measured again: \(shown)")
        #expect(!b.keptOffsetLogged)
        let offset = try #require(b.monitor.gyroscopeOffset)
        #expect(simd_length(offset - SIMD3(Self.otherOffset)) < 0.3, "the new remote's offset: \(offset)")
        #expect(simd_length(offset - first) > 5)
        b.virtual.stopMotion()
        other.stopMotion()
    }

    /// No reading for a second, connection kept (firmware 2.1.x sends none while it vibrates): the offset may
    /// have changed and nothing measured it.
    @Test func aGapInTheGyroscopesReadingsForgetsTheOffset() async throws {
        let b = try await bench()
        _ = try await calibrated(b)
        b.monitor.isAccelerometerOn = false
        await b.simulator.advance(by: .milliseconds(200))
        b.virtual.stopMotion()
        await b.simulator.advance(by: .seconds(1))
        b.virtual.startMotion(Self.rest())
        await b.simulator.advance(by: .milliseconds(200))
        #expect(b.remote.connectionState == .connected)

        b.monitor.isAccelerometerOn = true
        let shown = await statuses(b, for: .seconds(2))
        #expect(shown.contains(where: isCalibrating), "measured again: \(shown)")
        #expect(!b.keptOffsetLogged)
        b.virtual.stopMotion()
    }

    @Test func theGyroscopesOwnStopForgetsTheOffset() async throws {
        let b = try await bench()
        _ = try await calibrated(b)
        b.monitor.isAccelerometerOn = false
        await b.simulator.advance(by: .milliseconds(200))
        b.monitor.isGyroscopeOn = false
        #expect(b.monitor.gyroscopeOffset == nil, "neither sensor runs")
        b.monitor.isGyroscopeOn = true
        await b.simulator.advance(by: .milliseconds(200))

        b.monitor.isAccelerometerOn = true
        let shown = await statuses(b, for: .seconds(2))
        #expect(shown.contains(where: isCalibrating), "measured again: \(shown)")
        #expect(!b.keptOffsetLogged)
        b.virtual.stopMotion()
    }

    /// Both sensors suspended (another tab, the background, Rotation Lab): measured again on return, as before.
    @Test func resumingAfterASuspensionMeasuresTheOffsetAgain() async throws {
        let b = try await bench()
        _ = try await calibrated(b)
        b.monitor.isActive = false
        await b.simulator.settle()
        #expect(b.monitor.gyroscopeOffset == nil)
        await b.simulator.advance(by: .milliseconds(500))

        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.monitor.gyroscopeOffset == nil)
        let shown = await statuses(b, for: .seconds(2))
        #expect(shown == [.initializing, .calibrating(needsStillness: false), nil], "\(shown)")
        #expect(!b.keptOffsetLogged)
        b.virtual.stopMotion()
    }

    // MARK: The estimator's rule

    /// 20 readings per second at rest with `offset`, from `start` for `count` readings.
    private func feed(_ estimator: inout RemoteAttitudeEstimator, from start: ContinuousClock.Instant, count: Int,
                      accelerometer: Bool = true) {
        let offset = Self.offset
        for index in 0..<count {
            let time = start + .milliseconds(50 * index)
            if accelerometer {
                estimator.acceleration(XRCMotionSample(value: XRCMotionVector(x: 0, y: 0, z: 1), receivedAt: time))
            }
            estimator.rotationRate(XRCMotionSample(value: XRCMotionVector(x: offset.x, y: offset.y, z: offset.z),
                                                   receivedAt: time))
        }
    }

    @Test func theEstimatorKeepsTheOffsetWhileTheGyroscopesReadingsGoOn() {
        let start = ContinuousClock.now
        var estimator = RemoteAttitudeEstimator()
        feed(&estimator, from: start, count: 30)
        #expect(estimator.isCalibrated)
        let offset = estimator.offset

        estimator.accelerometerStopped()
        #expect(estimator.attitude == nil && estimator.isOffsetKept && estimator.isCalibrated)
        feed(&estimator, from: start + .milliseconds(1500), count: 10, accelerometer: false)
        #expect(estimator.isOffsetKept && estimator.isCalibrated)
        // Gravity again, then the next gyroscope step confirms the offset.
        feed(&estimator, from: start + .milliseconds(2000), count: 2)
        #expect(!estimator.isOffsetKept && estimator.isCalibrated)
        #expect(estimator.offset == offset)
        let attitude = estimator.attitude
        #expect(abs(attitude?.turned ?? .infinity) < 1e-9, "no rotation integrated across the stop")
        #expect(attitude?.isCalibrated == true && attitude?.followsTurns == true)
    }

    @Test func theEstimatorForgetsAKeptOffsetAfterAGapInTheGyroscopesReadings() {
        let start = ContinuousClock.now
        var estimator = RemoteAttitudeEstimator()
        feed(&estimator, from: start, count: 30)
        estimator.accelerometerStopped()
        // 0.4 s without a reading: longer than a gyroscope step may be (0.3 s), shorter than a restart (2 s).
        feed(&estimator, from: start + .milliseconds(1450 + 400), count: 2, accelerometer: false)
        #expect(!estimator.isCalibrated && !estimator.isOffsetKept)
        #expect(estimator.restarts == 0)
    }

    @Test func theEstimatorForgetsAKeptOffsetWhenTheGyroscopeStops() {
        let start = ContinuousClock.now
        var estimator = RemoteAttitudeEstimator()
        feed(&estimator, from: start, count: 30)
        estimator.accelerometerStopped()
        estimator.gyroscopeStopped()
        #expect(!estimator.isCalibrated && !estimator.isOffsetKept)
    }

    /// The gyroscope stopping alone keeps the offset, as before: the accelerometer still follows the remote.
    @Test func theEstimatorStillKeepsItsOffsetWhenOnlyTheGyroscopeStops() {
        let start = ContinuousClock.now
        var estimator = RemoteAttitudeEstimator()
        feed(&estimator, from: start, count: 30)
        estimator.gyroscopeStopped()
        #expect(estimator.isCalibrated && !estimator.isOffsetKept)
    }
}
#endif
