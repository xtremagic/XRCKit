#if os(iOS)
import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting
@testable import XRCKitUI

/// Rotation Lab works only while its page is shown in the Motion tab in use: the rest of the tab is suspended
/// meanwhile and comes back exactly as the user left it; one consumer at a time, nothing left running. It
/// measures the angle turned around the vertical and lists the turns XRCKit's detector recognizes.
/// On XRCKit's real engine with a virtual remote and a manual clock; synthetic motion only.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct RotationLabModelTests {
    @MainActor struct Rig {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let model: XRCDashboardModel

        var monitor: MotionMonitor { model.motion }
        var lab: RotationLabModel { model.motion.rotationLab }
        var streams: Int { model.remote.motion.streamCount }
        var sensorsStreaming: Bool { virtual.isStreamingAcceleration || virtual.isStreamingRotation }

        func show(_ tab: DashboardTab) async {
            model.activity.selectedTab = tab
            await simulator.settle()
        }

        func openLab() async {
            lab.isShown = true
            await simulator.settle()
        }

        func leaveLab() async {
            lab.isShown = false
            await simulator.settle()
        }

        func entries(_ title: String) -> Int { model.log.entries.count { $0.title == title } }
    }

    /// Accelerometer readings and gyroscope readings: the lab's two streams.
    static let labStreamCount = 2

    private func rig(motion: XRCMotionScenario = .flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 1))
        async throws -> Rig {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 10_000))
        await simulator.settle()
        virtual.startMotion(motion)
        return Rig(simulator: simulator, virtual: virtual, model: model)
    }

    /// Flat for 1.5 s (the gyroscope's offset is measured), a turn around the vertical, then flat.
    /// Positive `degreesPerSecond` is counterclockwise seen from above.
    private static func turn(degreesPerSecond: Double, for duration: Duration) -> XRCMotionScenario {
        XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: degreesPerSecond, for: duration))
            .then(.flat())
    }

    // MARK: Opening and leaving

    @Test func openingSuspendsMotionAndLeavingRestoresItUntouched() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        rig.monitor.isAccelerometerOn = true
        rig.monitor.isTurnsOn = true          // the gyroscope switch stays off
        await rig.simulator.settle()
        #expect(rig.monitor.isActive)
        #expect(rig.streams == 3, "accelerometer, orientation changes, turns")

        await rig.openLab()
        #expect(!rig.monitor.isActive, "Motion's own work is suspended while the lab is shown")
        #expect(!rig.monitor.isAccelerometerRunning && !rig.monitor.isGyroscopeRunning && !rig.monitor.isTurnsRunning)
        #expect(rig.lab.isActive && rig.lab.isRunning)
        #expect(rig.streams == Self.labStreamCount, "the lab is the one consumer")
        #expect(rig.virtual.isStreamingAcceleration && rig.virtual.isStreamingRotation)
        #expect(rig.monitor.isAccelerometerOn && !rig.monitor.isGyroscopeOn && rig.monitor.isTurnsOn,
                "the lab never changes Motion's switches")
        #expect(rig.entries("Rotation Lab started") == 1)

        await rig.leaveLab()
        #expect(!rig.lab.isRunning && !rig.lab.isActive)
        #expect(rig.monitor.isActive)
        #expect(rig.monitor.isAccelerometerOn && !rig.monitor.isGyroscopeOn && rig.monitor.isTurnsOn)
        #expect(rig.monitor.isAccelerometerRunning && !rig.monitor.isGyroscopeRunning && rig.monitor.isTurnsRunning)
        #expect(rig.streams == 3, "Motion exactly as the user left it")
        #expect(rig.entries("Rotation Lab paused") == 1)
        rig.virtual.stopMotion()
    }

    @Test func withMotionSwitchesOffTheLabStillMeasuresAndLeavesNothingBehind() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        #expect(rig.streams == 0)
        await rig.openLab()
        #expect(rig.streams == Self.labStreamCount)
        await rig.leaveLab()
        #expect(rig.streams == 0)
        #expect(!rig.sensorsStreaming, "XRCKit turns the sensors off once nothing reads them")
        #expect(!rig.monitor.isAccelerometerOn && !rig.monitor.isGyroscopeOn && !rig.monitor.isTurnsOn)
        rig.virtual.stopMotion()
    }

    @Test func quickOpeningsAndLeavingsNeverDuplicateStreams() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        rig.monitor.isAccelerometerOn = true
        rig.monitor.isGyroscopeOn = true
        await rig.simulator.settle()
        // No settling between changes: every start and stop happens back to back.
        for _ in 0..<25 {
            rig.lab.isShown = true
            rig.lab.isShown = false
            rig.lab.isShown = true
        }
        await rig.simulator.advance(by: .milliseconds(500))
        #expect(rig.streams == Self.labStreamCount)
        #expect(rig.lab.isRunning && !rig.monitor.isActive)

        rig.lab.isShown = false
        await rig.simulator.settle()
        #expect(rig.streams == 3, "accelerometer, orientation changes, gyroscope")
        rig.virtual.stopMotion()
    }

    // MARK: Activity

    @Test func otherTabsBackgroundCoverAndCloseSuspendTheLab() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.openLab()
        let epoch = rig.lab.referenceEpoch

        await rig.show(.haptics)
        #expect(!rig.lab.isRunning && rig.streams == 0)
        #expect(rig.lab.isShown, "the page stays pushed in the Motion tab")
        #expect(!rig.monitor.isActive)
        await rig.show(.motion)
        #expect(rig.lab.isRunning && rig.streams == Self.labStreamCount)
        #expect(!rig.monitor.isActive, "back on the lab, not on the rest of Motion")
        #expect(rig.lab.referenceEpoch > epoch, "resuming starts from a new reference")
        #expect(rig.entries("Rotation Lab resumed") == 1)

        rig.model.activity.isForeground = false
        await rig.simulator.settle()
        #expect(!rig.lab.isRunning && rig.streams == 0)
        rig.model.activity.isForeground = true
        await rig.simulator.settle()
        #expect(rig.lab.isRunning)

        rig.model.isCovered = true
        await rig.simulator.settle()
        #expect(!rig.lab.isRunning && rig.streams == 0)
        rig.model.isCovered = false
        await rig.simulator.settle()
        #expect(rig.lab.isRunning)

        let labEntries = { rig.model.log.entries.count { $0.title.hasPrefix("Rotation Lab") } }
        let before = labEntries()
        rig.model.close()
        await rig.simulator.advance(by: .seconds(1))
        #expect(!rig.lab.isRunning && rig.streams == 0)
        #expect(!rig.sensorsStreaming)
        rig.lab.isShown = false
        rig.lab.isShown = true
        await rig.simulator.settle()
        #expect(!rig.lab.isRunning, "a closed dashboard starts nothing")
        #expect(labEntries() == before, "nothing logged after close")
        rig.virtual.stopMotion()
    }

    @Test func anExclusiveOperationRefusesTheStartButNotWhatRuns() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        rig.model.exclusiveOperation = "Busy"
        await rig.openLab()
        #expect(!rig.lab.isRunning && rig.streams == 0)
        #expect(rig.lab.unavailableReason == "Busy")
        #expect(rig.entries("Rotation Lab refused") == 1)

        rig.model.exclusiveOperation = nil
        await rig.simulator.settle()
        #expect(rig.lab.isRunning && rig.streams == Self.labStreamCount, "what waited starts when the operation ends")
        #expect(rig.lab.unavailableReason == nil)

        rig.model.exclusiveOperation = "Busy"
        await rig.simulator.settle()
        #expect(rig.lab.isRunning, "running, it goes on")
        await rig.leaveLab()
        #expect(rig.streams == 0)
        await rig.openLab()
        #expect(!rig.lab.isRunning, "but it doesn't start again during the operation")
        rig.model.exclusiveOperation = nil
        rig.virtual.stopMotion()
    }

    @Test func aDisconnectedRemoteIsReportedAndNothingIsLeftRunning() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.openLab()
        #expect(rig.lab.unavailableReason == nil)

        rig.model.disconnect()
        await rig.simulator.settle()
        #expect(rig.lab.unavailableReason == "Not connected")
        await rig.leaveLab()
        #expect(rig.streams == 0)
        #expect(!rig.sensorsStreaming)
        rig.virtual.stopMotion()
    }

    // MARK: Measurement

    /// Quarter turns of 90° and half turns of 180°. A turn starting at full speed between two readings (a
    /// synthetic step) loses up to one reading's interval of rotation at its start: the tolerance allows it.
    @Test(arguments: [(-90.0, 1.0), (90.0, 1.0), (-120.0, 1.5), (120.0, 1.5)])
    func quarterAndHalfTurnsInBothDirections(degreesPerSecond: Double, seconds: Double) async throws {
        let rig = try await rig(motion: Self.turn(degreesPerSecond: degreesPerSecond, for: .seconds(seconds)))
        await rig.show(.motion)
        await rig.openLab()
        await rig.simulator.advance(by: .seconds(4))

        let expected = -degreesPerSecond * seconds   // clockwise positive
        let clockwise = expected > 0
        #expect(rig.lab.calibration == .ready)
        let tolerance = abs(degreesPerSecond) * 0.05 + 2   // one reading at 20 per second, plus a margin
        #expect(abs(rig.lab.angle - expected) < tolerance, "angle \(rig.lab.angle), expected \(expected)")
        let result = try #require(rig.lab.results.first)
        #expect(rig.lab.results.count == 1)
        #expect(result.direction == (clockwise ? .clockwise : .counterclockwise))
        #expect(result.size == (abs(expected) < 135 ? .quarter : .half))
        #expect(abs(result.angle - abs(expected)) < 10)
        #expect(rig.lab.counts == (clockwise ? .init(clockwise: 1, counterclockwise: 0)
                                             : .init(clockwise: 0, counterclockwise: 1)))
        #expect(rig.lab.current == nil, "the gesture ended with the turn")
        #expect(rig.entries("Rotation Lab turn: \(result.turn)") == 1)
        rig.virtual.stopMotion()
    }

    @Test func aGestureUnderWayIsFollowed() async throws {
        let rig = try await rig(motion: Self.turn(degreesPerSecond: -90, for: .seconds(2)))
        await rig.show(.motion)
        await rig.openLab()
        await rig.simulator.advance(by: .milliseconds(2500))   // 1 s into the turn
        let gesture = try #require(rig.lab.current)
        #expect(gesture.direction == .clockwise)
        #expect(gesture.angle > 60 && gesture.angle < 120, "about 90° so far: \(gesture.angle)")
        #expect(rig.lab.rate > 80, "clockwise rate positive: \(rig.lab.rate)")
        rig.virtual.stopMotion()
    }

    @Test func resetAndClear() async throws {
        let rig = try await rig(motion: Self.turn(degreesPerSecond: 90, for: .seconds(1)))
        await rig.show(.motion)
        await rig.openLab()
        await rig.simulator.advance(by: .seconds(4))
        #expect(abs(rig.lab.angle + 90) < 6)
        let epoch = rig.lab.referenceEpoch

        rig.lab.reset()
        #expect(rig.lab.angle == 0)
        #expect(rig.lab.referenceEpoch == epoch + 1)
        #expect(rig.lab.results.count == 1, "reset keeps the results")
        await rig.simulator.advance(by: .seconds(1))
        #expect(abs(rig.lab.angle) < 1)

        rig.lab.clearResults()
        #expect(rig.lab.results.isEmpty && rig.lab.counts == .init())
        #expect(rig.lab.isRunning)
        rig.virtual.stopMotion()
    }

    /// A synthetic constant gyroscope offset of about 9 °/s in all (above XRCKit's 8 °/s rest threshold): the
    /// angle is measured from the offset learned at rest, not drifting.
    @Test func aStillRemoteWithALargeGyroscopeOffsetDoesNotDrift() async throws {
        let offset = XRCMotionVector(x: -6, y: 5, z: 4)
        let still = XRCMotionScenario.steady(.init(acceleration: XRCMotionVector(x: 0, y: 0, z: 1), rotationRate: offset))
            .noise(acceleration: 0.004, rotationRate: 0.3, seed: 3)
        let rig = try await rig(motion: still)
        await rig.show(.motion)
        await rig.openLab()
        for _ in 0..<60 {
            await rig.simulator.advance(by: .seconds(1))
            #expect(abs(rig.lab.angle) < 2, "angle \(rig.lab.angle)")
        }
        #expect(rig.lab.calibration == .ready)
        #expect(rig.lab.isStill)
        #expect(rig.lab.results.isEmpty, "no false turn")
        #expect(abs(rig.lab.rate) <= 1)
        rig.virtual.stopMotion()
    }

    /// Before the offset is measured nothing is integrated; readings interrupted for more than 2 s (a
    /// disconnection) restart the reference: a new epoch, so the dial jumps instead of animating.
    @Test func calibrationAndALongInterruptionStartANewReference() async throws {
        let rig = try await rig(motion: .flat())
        await rig.show(.motion)
        await rig.openLab()
        await rig.simulator.advance(by: .milliseconds(300))
        #expect(rig.lab.calibration == .measuring)
        await rig.simulator.advance(by: .seconds(2))
        #expect(rig.lab.calibration == .ready)
        let epoch = rig.lab.referenceEpoch

        rig.virtual.stopMotion()
        await rig.simulator.advance(by: .seconds(3))
        rig.virtual.startMotion(.flat())
        await rig.simulator.advance(by: .milliseconds(300))
        #expect(rig.lab.referenceEpoch == epoch + 1)
        #expect(rig.lab.angle == 0)
        #expect(rig.lab.calibration == .measuring, "measured again: it may be another remote")
        await rig.simulator.advance(by: .seconds(2))
        #expect(rig.lab.calibration == .ready)
        #expect(rig.lab.isRunning && rig.streams == Self.labStreamCount)
        rig.virtual.stopMotion()
    }

    @Test func sensitivityAppliesWhileRunning() async throws {
        let rig = try await rig(motion: Self.turn(degreesPerSecond: -40, for: .seconds(1)))
        await rig.show(.motion)
        rig.lab.sensitivity = .sensitive
        await rig.openLab()
        await rig.simulator.advance(by: .seconds(4))
        // 40°: below Standard's 60°, above Sensitive's 20°.
        let result = try #require(rig.lab.results.first)
        #expect(result.direction == .clockwise && result.size == .other)
        #expect(rig.monitor.turnProfile == .standard, "Motion's own setting is untouched")
        rig.virtual.stopMotion()
    }
}
#endif
