#if os(iOS)
import Foundation
import simd
import Testing
@testable import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The Motion tab works only while it is in use: hidden, it holds no sensor stream, computes nothing and
/// keeps the user's switches; shown again, it starts over from gravity without integrating the pause.
/// On XRCKit's real engine with a virtual remote and a manual clock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MotionLifecycleTests {
    @MainActor struct Bench {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let remote: XRCRemote
        let log: EventLog
        let monitor: MotionMonitor

        /// The streams XRCKit holds for every consumer.
        var streams: Int { remote.motion.streamCount }
    }

    @MainActor final class Counter {
        var value = 0
    }

    private func bench() async throws -> Bench {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let log = EventLog(capacity: 500)
        let monitor = MotionMonitor(remote: remote, log: log)
        await simulator.settle()
        return Bench(simulator: simulator, virtual: virtual, remote: remote, log: log, monitor: monitor)
    }

    private func allOn(_ monitor: MotionMonitor) {
        monitor.isAccelerometerOn = true
        monitor.isGyroscopeOn = true
        monitor.isTurnsOn = true
    }

    /// Flat for 1.5 s (calibration), a quarter turn counterclockwise in 1 s, then flat.
    private let quarterTurn = XRCMotionScenario.flat(for: .milliseconds(1500))
        .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 90, for: .seconds(1)))

    // MARK: Hidden

    @Test func aHiddenTabOpensNoStreamAndComputesNothing() async throws {
        let b = try await bench()
        allOn(b.monitor)
        #expect(!b.monitor.isActive, "the Motion tab isn't the one shown at first")
        b.virtual.startMotion(quarterTurn.then(.flat()))
        await b.simulator.advance(by: .seconds(3))

        #expect(b.streams == 0)
        #expect(b.remote.motion.accelerometerState == .off && b.remote.motion.gyroscopeState == .off)
        #expect(!b.monitor.isAccelerometerRunning && !b.monitor.isGyroscopeRunning && !b.monitor.isTurnsRunning)
        #expect(b.monitor.attitude == nil, "no orientation computed")
        #expect(b.monitor.accelerations.isEmpty && b.monitor.rotationRates.isEmpty)
        #expect(b.monitor.turns.isEmpty, "no turn detection")
        #expect(!b.log.entries.contains { $0.title.hasPrefix("Orientation:") || $0.title.hasPrefix("Turn:") })
        // The user's choice is kept, ready for the tab.
        #expect(b.monitor.isAccelerometerOn && b.monitor.isGyroscopeOn && b.monitor.isTurnsOn)
        b.virtual.stopMotion()
    }

    @Test func showingStartsTheStreamsAndHidingEndsThem() async throws {
        let b = try await bench()
        allOn(b.monitor)
        b.virtual.startMotion(quarterTurn.then(.flat()))
        b.monitor.isActive = true
        await b.simulator.settle()
        // Accelerometer and orientation changes, gyroscope, turns: one each.
        #expect(b.streams == 4)
        #expect(b.remote.motion.accelerometerState == .on && b.remote.motion.gyroscopeState == .on)
        await b.simulator.advance(by: .seconds(3))
        #expect(b.monitor.attitude != nil)
        #expect(!b.monitor.accelerations.isEmpty && !b.monitor.rotationRates.isEmpty)
        let turns = b.monitor.turns
        #expect(!turns.isEmpty, "the quarter turn was recognized")

        b.monitor.isActive = false
        await b.simulator.settle()
        #expect(b.streams == 0)
        #expect(b.remote.motion.accelerometerState == .off && b.remote.motion.gyroscopeState == .off,
                "nothing else needs the sensors: XRCKit turns them off")
        #expect(b.monitor.attitude == nil && b.monitor.accelerations.isEmpty && b.monitor.rotationRates.isEmpty)
        #expect(b.monitor.turns.count == turns.count, "results are kept")
        #expect(b.monitor.isAccelerometerOn && b.monitor.isGyroscopeOn && b.monitor.isTurnsOn)
        #expect(b.log.entries.filter { $0.title == "Motion paused" }.count == 1)
        #expect(b.log.entries.filter { $0.title == "Motion resumed" }.count == 1)

        // Hidden, readings that keep coming change nothing.
        let entries = b.log.entries.count
        await b.simulator.advance(by: .seconds(2))
        #expect(b.monitor.attitude == nil && b.monitor.accelerations.isEmpty)
        #expect(b.log.entries.count == entries)
        b.virtual.stopMotion()
    }

    @Test func anotherConsumersStreamsAreLeftAlone() async throws {
        let b = try await bench()
        // Another part of the app reads the accelerometer on its own.
        let readings = b.remote.motion.accelerations()
        let received = Counter()
        let other = Task { for await _ in readings { received.value += 1 } }
        b.virtual.startMotion(.flat())
        b.monitor.isAccelerometerOn = true
        for _ in 0..<5 {
            b.monitor.isActive = true
            await b.simulator.advance(by: .milliseconds(300))
            b.monitor.isActive = false
            await b.simulator.advance(by: .milliseconds(300))
        }
        #expect(b.streams == 1, "only the other consumer's stream")
        #expect(b.remote.motion.accelerometerState == .on)
        // The hidden tab doesn't read the values another consumer receives.
        #expect(b.monitor.acceleration == nil && b.monitor.orientation == nil && b.monitor.accelerometerRate == nil)
        let before = received.value
        await b.simulator.advance(by: .seconds(1))
        #expect(received.value > before, "the other stream still receives readings")
        other.cancel()
        b.virtual.stopMotion()
    }

    // MARK: Resuming

    @Test func resumingDoesntIntegrateThePause() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        // Flat, a quarter turn while shown; another quarter turn while hidden; then still.
        b.virtual.startMotion(quarterTurn
            .then(.flat(for: .seconds(1)))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 90, for: .seconds(1)))
            .then(.flat()))
        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .milliseconds(3000))
        let shown = try #require(b.monitor.attitude)
        #expect(shown.isCalibrated)
        #expect(abs(shown.turned - 90) < 5, "turned \(shown.turned)")

        b.monitor.isActive = false
        await b.simulator.advance(by: .milliseconds(2500))   // the second quarter turn happens meanwhile

        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .milliseconds(200))
        let resumed = try #require(b.monitor.attitude)
        #expect(resumed.turned == 0, "the pause isn't integrated: no 90° nor 180°")
        #expect(!resumed.isCalibrated, "the offset is measured again: Calibrating…")
        // Starts again from gravity, the current heading as the reference: top away, straight on screen.
        let top = resumed.rotation.act(SIMD3(0, 1, 0))
        #expect(simd_length(top - SIMD3(0, 1, 0)) < 0.02, "top \(top)")
        #expect(abs(RemoteFigureGeometryTests.longAxisAngle(resumed.rotation)) < 0.5)

        await b.simulator.advance(by: .milliseconds(1500))
        let settled = try #require(b.monitor.attitude)
        #expect(settled.isCalibrated)
        #expect(abs(settled.turned) < 1, "no fictitious motion: \(settled.turned)")
        b.virtual.stopMotion()
    }

    @Test func aQuickSwitchDoesntIntegrateEither() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        b.virtual.startMotion(XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 180, for: .seconds(2)))
            .then(.flat()))
        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .milliseconds(1700))
        // Away for 150 ms while turning at 180 °/s: 27° the figure must not invent.
        b.monitor.isActive = false
        await b.simulator.advance(by: .milliseconds(150))
        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .milliseconds(100))
        let resumed = try #require(b.monitor.attitude)
        #expect(resumed.turned == 0)
        #expect(!resumed.isCalibrated)
        b.virtual.stopMotion()
    }

    @Test func resumeThenResetIsStraight() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        b.virtual.startMotion(XRCMotionScenario.flat(for: .seconds(3))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 45, for: .seconds(1)))
            .then(.flat()))
        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .milliseconds(500))
        b.monitor.isActive = false
        await b.simulator.advance(by: .milliseconds(500))
        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .milliseconds(3500))   // calibrated, then turned 45°
        let turned = try #require(b.monitor.attitude)
        #expect(turned.isCalibrated)
        #expect(abs(turned.turned - 45) < 5, "turned \(turned.turned)")
        b.monitor.resetOrientation()
        let reset = try #require(b.monitor.attitude)
        #expect(reset.turned == 0)
        #expect(abs(RemoteFigureGeometryTests.longAxisAngle(reset.rotation)) < 0.01)
        b.virtual.stopMotion()
    }

    // MARK: The user's choice

    @Test func navigationKeepsTheUsersChoice() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.turnProfile = .strict
        for _ in 0..<3 {
            b.monitor.isActive = true
            await b.simulator.settle()
            #expect(b.streams == 2, "accelerometer and orientation changes only")
            #expect(b.remote.motion.gyroscopeState == .off, "the gyroscope switched off stays off")
            b.monitor.isActive = false
            await b.simulator.settle()
            #expect(b.streams == 0)
        }
        #expect(b.monitor.isAccelerometerOn && !b.monitor.isGyroscopeOn && !b.monitor.isTurnsOn)
        #expect(b.monitor.turnProfile == .strict)
        // A setting changed while hidden applies when the tab is shown.
        b.monitor.isTurnsOn = true
        #expect(!b.monitor.isTurnsRunning)
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.monitor.isTurnsRunning && b.streams == 3)
        b.monitor.isActive = false
    }

    @Test func aHundredSwitchesLeaveOneStreamOfEachKindAtMost() async throws {
        let b = try await bench()
        allOn(b.monitor)
        b.virtual.startMotion(.flat())
        for cycle in 0..<100 {
            b.monitor.isActive = true
            if cycle % 7 == 0 { await Task.yield() }
            b.monitor.isActive = true   // repeated: nothing more
            b.monitor.isActive = false
            if cycle % 11 == 0 { await b.simulator.advance(by: .milliseconds(30)) }
        }
        await b.simulator.settle()
        #expect(b.streams == 0)
        #expect(b.remote.motion.accelerometerState == .off && b.remote.motion.gyroscopeState == .off)

        for _ in 0..<100 {
            b.monitor.isActive.toggle()
            b.monitor.reconcile()   // idempotent
        }
        b.monitor.isActive = true
        b.monitor.reconcile()
        await b.simulator.settle()
        #expect(b.streams == 4, "accelerometer, orientation changes, gyroscope, turns: one each")
        await b.simulator.advance(by: .milliseconds(500))
        #expect(b.monitor.attitude != nil)
        b.monitor.isActive = false
        await b.simulator.settle()
        #expect(b.streams == 0)
        b.virtual.stopMotion()
    }

    // MARK: Exclusive operation and closing

    @Test func nothingStartsDuringAnExclusiveOperation() async throws {
        let b = try await bench()
        allOn(b.monitor)
        b.monitor.exclusiveOperation = "Updating the firmware"
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.streams == 0, "shown during the operation: waits")
        #expect(b.monitor.isAccelerometerOn && b.monitor.isGyroscopeOn && b.monitor.isTurnsOn)
        b.monitor.exclusiveOperation = nil
        await b.simulator.settle()
        #expect(b.streams == 4, "starts when it ends")
        b.monitor.exclusiveOperation = "Updating the firmware"
        await b.simulator.settle()
        #expect(b.streams == 4, "what runs stays")
        b.monitor.isActive = false
        await b.simulator.settle()
        #expect(b.streams == 0, "stopping is always allowed")
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.streams == 0)
        b.monitor.exclusiveOperation = nil
        b.monitor.isActive = false
    }

    @Test func aClosedMonitorStartsNothing() async throws {
        let b = try await bench()
        allOn(b.monitor)
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.streams == 4)
        b.monitor.isClosed = true
        await b.simulator.settle()
        #expect(b.streams == 0)
        b.monitor.isActive = false
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.streams == 0)
    }
}
#endif
