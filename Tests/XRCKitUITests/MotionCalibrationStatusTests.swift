#if os(iOS)
import Foundation
import Testing
@testable import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The Motion tab's status while the figure gets ready (`MotionMonitor.display.status`): Initializing… from the
/// switch until the readings the figure needs arrive, Calibrating… only while the gyroscope's offset is really
/// being measured, "Keep the remote still." when that lasts, and nothing while no progress can be made
/// (disconnected, unsupported, failed, refused, tab not in use). Each change is shown at the moment the engine's
/// state changes. One timer only, while readings are awaited from a sensor XRCKit reports on: after
/// `MotionMonitor.noDataTimeout` without them, "no data" replaces Initializing… until the first reading. On
/// XRCKit's real engine with a virtual remote and a manual clock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MotionCalibrationStatusTests {
    @MainActor struct Bench {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let remote: XRCRemote
        let clock: XRCVirtualClock
        let monitor: MotionMonitor

        var status: MotionMonitor.Readout.Status? { monitor.display.status }
    }

    private func bench(firmware: XRCVirtualFirmware = .v2_1_2) async throws -> Bench {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: firmware)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let clock = try #require(simulator.virtualClock)
        let monitor = MotionMonitor(remote: remote, log: EventLog(capacity: 500), clock: clock)
        monitor.isActive = true
        await simulator.settle()
        return Bench(simulator: simulator, virtual: virtual, remote: remote, clock: clock, monitor: monitor)
    }

    /// At rest on a table, with a real sensor's noise.
    private let rest = XRCMotionScenario.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 3)
    /// Held in a hand: the gyroscope never settles enough to measure its offset.
    private let handHeld = XRCMotionScenario.flat().noise(acceleration: 0.01, rotationRate: 3, seed: 4)

    /// The status the engine's state calls for, computed independently of the monitor's code path. While the
    /// figure waits for a sensor's readings, `.initializing` stands for that sensor (`awaited`): "no data" may
    /// replace it only if XRCKit reports that sensor on (the timing has its own tests).
    private func expectedStatus(_ b: Bench) -> (status: MotionMonitor.Readout.Status?, awaited: MotionChartHistory.Sensor?) {
        let motion = b.remote.motion
        let receiving: (XRCSensorState) -> Bool = { $0 == .starting || $0 == .on }
        guard b.monitor.isActive, b.monitor.isAccelerometerRunning, receiving(motion.accelerometerState) else { return (nil, nil) }
        guard let attitude = b.monitor.attitude else { return (.initializing, .accelerometer) }
        guard b.monitor.isGyroscopeRunning, receiving(motion.gyroscopeState), motion.accelerometerState == .on else {
            return (nil, nil)
        }
        guard attitude.followsTurns else { return (.initializing, .gyroscope) }
        guard attitude.isCalibrated else { return (.calibrating(needsStillness: b.monitor.isCalibrationSlow), nil) }
        return (nil, nil)
    }

    /// Whether the status shown is the one the engine's state calls for.
    private func showsExpectedStatus(_ b: Bench) -> Bool {
        let expected = expectedStatus(b)
        if case .noData(let sensor) = b.status {
            let state = sensor == .accelerometer ? b.remote.motion.accelerometerState : b.remote.motion.gyroscopeState
            return expected.awaited == sensor && state == .on
        }
        return b.status == expected.status
    }

    /// Moves time forward in 25 ms steps (half the readings' interval, aligned with them) and checks, after each, that the status shown is the engine's: it
    /// appears and goes at the step where the engine changes, never later. Returns each status shown with the
    /// time it appeared.
    @discardableResult
    private func follow(_ b: Bench, for duration: Duration, sourceLocation: SourceLocation = #_sourceLocation) async
        -> [(time: ContinuousClock.Instant, status: MotionMonitor.Readout.Status?)] {
        var shown: [(time: ContinuousClock.Instant, status: MotionMonitor.Readout.Status?)] = [(b.clock.now, b.status)]
        let end = b.clock.now + duration
        while b.clock.now < end {
            await b.simulator.advance(by: .milliseconds(25))
            #expect(showsExpectedStatus(b), "\(String(describing: b.status)) at \(b.clock.now)", sourceLocation: sourceLocation)
            if b.status != shown.last?.status { shown.append((b.clock.now, b.status)) }
        }
        return shown
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    // MARK: Accelerometer alone

    @Test func theAccelerometerAloneInitializesUntilItsFirstReadingAndNeverCalibrates() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        #expect(b.status == .initializing, "shown at once, from the switch")
        await b.simulator.settle()
        // XRCKit turned the notifications on; no reading yet.
        #expect(b.remote.motion.accelerometerState == .on)
        #expect(b.monitor.attitude == nil)
        #expect(b.status == .initializing)

        let start = b.clock.now
        b.virtual.startMotion(rest)
        let shown = await follow(b, for: .seconds(2))
        #expect(shown.map(\.status) == [.initializing, nil], "ready at the first reading, then nothing more")
        let ready = try #require(shown.last?.time)
        #expect(ready - start <= .milliseconds(60), "one reading interval at 20 per second")
        #expect(b.monitor.display.figure == .init(followsTurns: false, isCalibrated: false))
        #expect(!shown.contains { if case .calibrating = $0.status { true } else { false } },
                "no calibration without the gyroscope")
        // The badge then shows XRCKit's own Still.
        #expect(b.monitor.display.hasOrientation && b.monitor.display.isStill)
        b.virtual.stopMotion()
    }

    @Test func theAccelerometersValuesStayWhileTheGyroscopeInitializesAndCalibrates() async throws {
        let b = try await bench()
        b.virtual.startMotion(rest)
        b.monitor.isAccelerometerOn = true
        await b.simulator.advance(by: .seconds(1))
        #expect(b.status == nil && b.monitor.display.acceleration != nil)

        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()
        #expect(b.status == .initializing, "the gyroscope's readings haven't arrived")
        #expect(b.monitor.display.figure != nil && b.monitor.display.acceleration != nil && b.monitor.display.hasOrientation,
                "what the accelerometer shows stays")
        await b.simulator.advance(by: .milliseconds(60))
        #expect(b.status == .calibrating(needsStillness: false))
        #expect(b.monitor.display.acceleration != nil && b.monitor.display.hasOrientation)
        await follow(b, for: .seconds(2))
        #expect(b.status == nil)
        b.virtual.stopMotion()
    }

    // MARK: Both sensors

    @Test func bothSensorsAtRestInitializeThenCalibrateForAboutASecond() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()
        #expect(b.status == .initializing)

        let start = b.clock.now
        b.virtual.startMotion(rest)
        let shown = await follow(b, for: .seconds(2))
        #expect(shown.map(\.status) == [.initializing, .calibrating(needsStillness: false), nil],
                "never the hint at rest")
        let calibrating = shown[1].time, ready = shown[2].time
        #expect(calibrating - start <= .milliseconds(60))
        // The offset is measured from readings spanning 0.8 s within a 1 s window.
        let calibration = seconds(ready - calibrating)
        #expect(calibration >= 0.8 && calibration <= 1.1, "calibrated after \(calibration) s at rest")
        #expect(b.monitor.gyroscopeOffset != nil)
        #expect(b.monitor.display.figure == .init(followsTurns: true, isCalibrated: true))
        #expect(b.monitor.display.isStill)
        b.virtual.stopMotion()
    }

    @Test func aLongCalibrationAsksToKeepTheRemoteStillThenEnds() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()

        let start = b.clock.now
        b.virtual.startMotion(handHeld)
        let held = await follow(b, for: .seconds(3))
        #expect(held.map(\.status) == [.initializing, .calibrating(needsStillness: false), .calibrating(needsStillness: true)])
        let waited = seconds(held[2].time - held[1].time)
        #expect(waited >= 1.95 && waited <= 2.06, "the hint after 2 s of readings without rest (\(waited) s)")
        #expect(b.monitor.gyroscopeOffset == nil, "a hand isn't still enough")
        #expect(held[1].time - start <= .milliseconds(60))

        // Put down: calibrated within about a second, the hint goes with Calibrating….
        b.virtual.startMotion(rest)
        let put = await follow(b, for: .seconds(2))
        #expect(put.map(\.status) == [.calibrating(needsStillness: true), nil])
        #expect(b.monitor.gyroscopeOffset != nil && !b.monitor.isCalibrationSlow)
        b.virtual.stopMotion()
    }

    @Test func aGapInTheReadingsStartsTheWaitAgain() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()
        b.virtual.startMotion(handHeld)
        await b.simulator.advance(by: .milliseconds(1500))
        #expect(b.status == .calibrating(needsStillness: false))

        // No readings for a second (firmware 2.1.x sends none while it vibrates): not time spent moving.
        b.virtual.stopMotion()
        await b.simulator.advance(by: .seconds(1))
        b.virtual.startMotion(handHeld)
        let shown = await follow(b, for: .milliseconds(1900))
        #expect(shown.map(\.status) == [.calibrating(needsStillness: false)])
        await follow(b, for: .milliseconds(200))
        #expect(b.status == .calibrating(needsStillness: true))
        b.virtual.stopMotion()
    }

    @Test func resetOrientationKeepsTheCalibration() async throws {
        let b = try await bench()
        b.virtual.startMotion(rest)
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.advance(by: .seconds(2))
        #expect(b.status == nil)
        b.monitor.resetOrientation()
        await follow(b, for: .seconds(1))
        #expect(b.status == nil && b.monitor.gyroscopeOffset != nil)
        b.virtual.stopMotion()
    }

    @Test func theGyroscopeAloneShowsNoStatus() async throws {
        let b = try await bench()
        b.virtual.startMotion(rest)
        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()
        #expect(b.status == nil)
        await follow(b, for: .seconds(2))
        #expect(b.status == nil && b.monitor.display.figure == nil)
        b.virtual.stopMotion()
    }

    // MARK: Nothing under way: no indicator

    @Test func noIndicatorWithoutARemote() async throws {
        let simulator = XRCSimulator()
        let remote = simulator.makeRemote()
        let monitor = MotionMonitor(remote: remote, log: EventLog(capacity: 50), clock: try #require(simulator.virtualClock))
        monitor.isActive = true
        monitor.isAccelerometerOn = true
        monitor.isGyroscopeOn = true
        await simulator.advance(by: .seconds(3))
        #expect(remote.motion.accelerometerState == .waiting)
        #expect(monitor.display.status == nil, "waiting for the remote: the sensors' state says so")
    }

    @Test func noIndicatorForAnUnsupportedGyroscope() async throws {
        let features = XRCVirtualFirmware.allFeatures & ~(UInt32(1) << 9)
        let b = try await bench(firmware: .v22(features: features))
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()
        #expect(b.remote.motion.gyroscopeState == .unsupported)
        b.virtual.startMotion(rest)
        let shown = await follow(b, for: .seconds(3))
        #expect(shown.map(\.status) == [.initializing, nil], "the accelerometer's figure only, never Calibrating…")
        #expect(b.monitor.display.figure == .init(followsTurns: false, isCalibrated: false))
        b.virtual.stopMotion()
    }

    @Test func noIndicatorWhenTheAccelerometerFails() async throws {
        let b = try await bench()
        b.virtual.notificationErrors[GATT.accelerometer] = .communicationFailed("refused")
        b.virtual.startMotion(rest)
        b.monitor.isAccelerometerOn = true
        await b.simulator.advance(by: .seconds(1))
        guard case .failed = b.remote.motion.accelerometerState else {
            Issue.record("expected a failed accelerometer, got \(b.remote.motion.accelerometerState)")
            return
        }
        #expect(b.status == nil)
        b.virtual.stopMotion()
    }

    @Test func aDisconnectionEndsTheIndicatorAndTheReconnectionStartsOver() async throws {
        let b = try await bench()
        b.virtual.startMotion(handHeld)
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.advance(by: .seconds(1))
        #expect(b.status == .calibrating(needsStillness: false))

        b.virtual.leaveRange()
        await b.simulator.settle()
        #expect(b.remote.motion.accelerometerState == .waiting)
        #expect(b.status == nil, "no spinner while the remote is away")
        await follow(b, for: .seconds(3))
        #expect(b.status == nil)

        b.virtual.startMotion(rest)
        b.virtual.returnToRange()
        await b.simulator.advance(by: .seconds(10))
        #expect(b.remote.connectionState == .connected)
        #expect(b.status == nil, "measured again after the reconnection")
        #expect(b.monitor.gyroscopeOffset != nil)
        b.virtual.stopMotion()
    }

    @Test func suspendingHidesTheIndicatorAndResumingStartsOver() async throws {
        let b = try await bench()
        b.virtual.startMotion(rest)
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.advance(by: .seconds(2))
        #expect(b.status == nil)

        b.monitor.isActive = false
        await b.simulator.settle()
        #expect(b.status == nil)
        await follow(b, for: .seconds(1))

        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.status == .initializing, "the figure starts again from gravity")
        let shown = await follow(b, for: .seconds(2))
        #expect(shown.map(\.status) == [.initializing, .calibrating(needsStillness: false), nil])
        b.virtual.stopMotion()
    }

    @Test func aRefusedStartShowsTheReasonNotASpinner() async throws {
        let b = try await bench()
        b.monitor.isActive = false
        b.monitor.isAccelerometerOn = true
        b.monitor.exclusiveOperation = "Firmware update in progress"
        b.monitor.isActive = true
        b.virtual.startMotion(rest)
        await b.simulator.advance(by: .seconds(1))
        #expect(!b.monitor.isAccelerometerRunning)
        #expect(b.status == nil)

        // The operation ends: what waited starts, and its status shows at once.
        b.monitor.exclusiveOperation = nil
        #expect(b.monitor.isAccelerometerRunning)
        #expect(b.status == .initializing)
        await follow(b, for: .seconds(1))
        #expect(b.status == nil)
        b.virtual.stopMotion()
    }

    /// One task waits on the clock while readings are awaited from a sensor XRCKit reports on, none otherwise:
    /// not while XRCKit asks the remote, not while readings come, not once "no data" is shown.
    @Test func onlyTheWaitForReadingsWaitsOnTheClock() async throws {
        let b = try await bench()
        let waiting = b.clock.waitingTaskCount
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        #expect(b.remote.motion.accelerometerState == .starting)
        #expect(b.status == .initializing)
        #expect(!b.monitor.isWaitingForReadings, "XRCKit is asking the remote: its own timeout applies")
        await b.simulator.settle()
        #expect(b.remote.motion.accelerometerState == .on)
        #expect(b.monitor.isWaitingForReadings)
        #expect(b.clock.waitingTaskCount == waiting + 1, "one timer behind Initializing…")

        b.virtual.startMotion(rest)
        await follow(b, for: .seconds(2))
        #expect(b.status == nil)
        #expect(!b.monitor.isWaitingForReadings, "readings come: no timer")
        b.virtual.stopMotion()
        await b.simulator.advance(by: .seconds(1))
        #expect(!b.monitor.isWaitingForReadings, "the figure is shown: nothing awaited")
    }

    // MARK: No readings

    @Test func noReadingsForTwoSecondsShowNoDataInsteadOfInitializing() async throws {
        let b = try await bench()
        let waiting = b.clock.waitingTaskCount
        b.monitor.isAccelerometerOn = true
        await b.simulator.settle()
        #expect(b.remote.motion.accelerometerState == .on)
        let on = b.clock.now
        let shown = await follow(b, for: .seconds(3))
        #expect(shown.map(\.status) == [.initializing, .noData(.accelerometer)], "\(shown.map(\.status))")
        let noData = try #require(shown.last?.time)
        #expect(noData - on == MotionMonitor.noDataTimeout, "2 s after XRCKit reported it on: \(noData - on)")
        #expect(b.monitor.log.entries.filter { $0.title == "No accelerometer data" }.count == 1, "logged once")
        #expect(!b.monitor.isWaitingForReadings && b.clock.waitingTaskCount == waiting, "no timer once shown")
        #expect(b.monitor.display.figure == nil)
        #expect(!shown.contains { if case .calibrating = $0.status { true } else { false } })
    }

    @Test func aLateFirstReadingEndsNoDataAtOnce() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        await b.simulator.settle()
        await b.simulator.advance(by: .seconds(3))
        #expect(b.status == .noData(.accelerometer))

        let start = b.clock.now
        b.virtual.startMotion(rest)
        let shown = await follow(b, for: .seconds(1))
        #expect(shown.map(\.status) == [.noData(.accelerometer), nil], "ready at the first reading")
        #expect(try #require(shown.last?.time) - start <= .milliseconds(60))
        #expect(b.monitor.display.figure != nil)
        #expect(b.monitor.log.entries.contains { $0.title == "Accelerometer readings received" })
        b.virtual.stopMotion()
    }

    /// Gravity is shown; the gyroscope, on, sends nothing. Then its readings come: Calibrating….
    @Test func aSilentGyroscopeShowsNoDataThenCalibratesWhenItsReadingsCome() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()
        #expect(b.remote.motion.gyroscopeState == .on)
        // Accelerometer readings only, 20 per second.
        var shown: [MotionMonitor.Readout.Status?] = [b.status]
        for _ in 0..<60 {
            b.virtual.setAcceleration(XRCMotionVector(x: 0, y: 0, z: 1))
            await b.simulator.advance(by: .milliseconds(50))
            #expect(showsExpectedStatus(b))
            if b.status != shown.last { shown.append(b.status) }
        }
        #expect(shown == [.initializing, .noData(.gyroscope)], "\(shown)")
        #expect(b.monitor.display.figure == .init(followsTurns: false, isCalibrated: false), "gravity stays shown")
        #expect(b.monitor.log.entries.contains { $0.title == "No gyroscope data" })

        b.virtual.startMotion(rest)
        await b.simulator.advance(by: .milliseconds(60))
        #expect(b.status == .calibrating(needsStillness: false), "missing data is never taken for a calibration")
        await follow(b, for: .seconds(2))
        #expect(b.status == nil)
        b.virtual.stopMotion()
    }

    /// The switch asks the remote again: XRCKit turns the notifications off, then on, and the wait starts over.
    @Test func turningTheSensorOffAndOnRetries() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        await b.simulator.settle()
        await b.simulator.advance(by: .seconds(3))
        #expect(b.status == .noData(.accelerometer))

        b.monitor.isAccelerometerOn = false
        #expect(b.status == nil, "off: nothing awaited")
        await b.simulator.settle()
        #expect(b.remote.motion.accelerometerState == .off && !b.virtual.isStreamingAcceleration)
        #expect(!b.monitor.isWaitingForReadings)

        b.monitor.isAccelerometerOn = true
        await b.simulator.settle()
        #expect(b.virtual.isStreamingAcceleration, "subscribed again")
        #expect(b.status == .initializing, "a new wait")
        await b.simulator.advance(by: .milliseconds(1900))
        #expect(b.status == .initializing)
        b.virtual.startMotion(rest)
        await b.simulator.advance(by: .milliseconds(60))
        #expect(b.status == nil)
        #expect(!b.monitor.log.entries.contains { $0.title == "Accelerometer readings received" },
                "the wait ended with the switch, not with readings")
        b.virtual.stopMotion()
    }

    /// Away, the remote isn't expected to send anything: the sensors' state says so. The wait starts again when
    /// XRCKit reports the sensor on after the reconnection.
    @Test func aDisconnectionEndsTheWaitAndTheReconnectionStartsItAgain() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        await b.simulator.settle()
        await b.simulator.advance(by: .milliseconds(1500))
        #expect(b.status == .initializing)

        b.virtual.leaveRange()
        await b.simulator.settle()
        #expect(b.remote.motion.accelerometerState == .waiting)
        #expect(b.status == nil && !b.monitor.isWaitingForReadings)
        await follow(b, for: .seconds(3))
        #expect(b.status == nil, "never no data while away")

        b.virtual.returnToRange()
        for _ in 0..<200 where b.remote.motion.accelerometerState != .on { await b.simulator.advance(by: .milliseconds(25)) }
        #expect(b.remote.motion.accelerometerState == .on)
        let on = b.clock.now
        #expect(b.status == .initializing)
        let shown = await follow(b, for: .seconds(3))
        #expect(shown.map(\.status) == [.initializing, .noData(.accelerometer)])
        let noData = try #require(shown.last?.time) - on
        // The sensor turned on within the last 25 ms step.
        #expect(noData >= MotionMonitor.noDataTimeout - .milliseconds(25) && noData <= MotionMonitor.noDataTimeout,
                "counted from the reconnection: \(noData)")
    }

    @Test func leavingTheTabEndsTheWait() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        await b.simulator.settle()
        #expect(b.monitor.isWaitingForReadings)
        b.monitor.isActive = false
        #expect(b.status == nil && !b.monitor.isWaitingForReadings)
        await b.simulator.advance(by: .seconds(3))
        #expect(b.status == nil)
        #expect(!b.monitor.log.entries.contains { $0.title == "No accelerometer data" })
    }
}
#endif
