#if os(iOS)
import Foundation
import simd
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The Motion tab's attitude filter on simulated readings: a true attitude moved step by step, the readings a
/// remote would send for it (gravity, rotation rate in the remote's axes, an offset, some noise), at irregular
/// intervals. Deterministic: no randomness, no clock.
@MainActor
struct RemoteAttitudeEstimatorTests {
    /// A remote moved through a script, and the estimator that receives its readings.
    struct Script {
        var estimator = RemoteAttitudeEstimator()
        /// The true rotation from the remote's axes to the room's.
        var truth = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        /// The gyroscope's offset at rest, °/s, and the noise's amplitude on each axis.
        var offset = SIMD3<Double>(1.5, -2, 2.5)
        var noise = 0.15
        /// Intervals between readings, in seconds, used in turn: irregular, with a burst (1 ms) and long steps.
        var intervals: [Double] = [0.05, 0.03, 0.07, 0.001, 0.099, 0.05, 0.045, 0.06]
        var time = 0.0
        var gyroscope = true
        private var tick = 0
        private let start = ContinuousClock.now

        init(starting truth: simd_quatd = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)) {
            self.truth = truth
        }

        /// Readings while still, for `seconds`.
        mutating func hold(_ seconds: Double) {
            rotate(around: SIMD3(0, 0, 1), degrees: 0, over: seconds)
        }

        /// Turns the remote around an axis of the room (x right, y away, z up), like a hand: the speed rises
        /// and falls smoothly (raised cosine), peaking at twice the mean.
        mutating func rotate(around axis: SIMD3<Double>, degrees: Double, over seconds: Double) {
            let unit = simd_normalize(axis)
            let initial = truth
            let begin = time
            let end = time + seconds
            while time < end - 1e-9 {
                let step = min(intervals[tick % intervals.count], end - time)
                tick += 1
                time += step
                let phase = (time - begin) / seconds
                let angle = degrees * (phase - sin(2 * .pi * phase) / (2 * .pi))
                let rate = degrees / seconds * (1 - cos(2 * .pi * phase))   // °/s
                truth = (Self.quaternion(degrees: angle, around: unit) * initial).normalized
                send(rate: unit * rate)
            }
        }

        static func quaternion(degrees: Double, around axis: SIMD3<Double>) -> simd_quatd {
            simd_quatd(angle: degrees * .pi / 180, axis: simd_normalize(axis))
        }

        /// One reading of each sensor for the current truth (gyroscope first, like the firmware).
        mutating func send(rate: SIMD3<Double> = .zero, extraAcceleration: SIMD3<Double> = .zero) {
            let wobble = sin(Double(tick) * 2.3) * noise
            let instant = start.advanced(by: .seconds(time))
            if gyroscope {
                let body = truth.inverse.act(rate) + offset + SIMD3(wobble, -wobble, wobble * 0.5)
                estimator.rotationRate(XRCMotionSample(value: XRCMotionVector(x: body.x, y: body.y, z: body.z),
                                                       receivedAt: instant))
            }
            let gravity = truth.inverse.act(SIMD3(0, 0, 1) + extraAcceleration) + SIMD3(0.002, -0.002, 0.001) * wobble
            estimator.acceleration(XRCMotionSample(value: XRCMotionVector(x: gravity.x, y: gravity.y, z: gravity.z),
                                                   receivedAt: instant.advanced(by: .milliseconds(1))))
        }

        /// Moves time without readings (a gap).
        mutating func pause(_ seconds: Double) {
            time += seconds
        }

        /// The angle between the estimate and the truth, in degrees.
        var error: Double {
            guard let rotation = estimator.rotation else { return .infinity }
            let dot = min(abs(simd_dot(rotation.vector, truth.vector)), 1)
            return 2 * acos(dot) * 180 / .pi
        }

        func image(of axis: SIMD3<Double>) -> SIMD3<Double> {
            estimator.rotation?.act(axis) ?? .zero
        }
    }

    static func quaternion(degrees: Double, around axis: SIMD3<Double>) -> simd_quatd {
        simd_quatd(angle: degrees * .pi / 180, axis: simd_normalize(axis))
    }

    private func expectClose(_ a: SIMD3<Double>, _ b: SIMD3<Double>, within tolerance: Double = 0.03,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(simd_length(a - b) < tolerance, "\(a) vs \(b)", sourceLocation: sourceLocation)
    }

    // MARK: At rest

    @Test func stillFlatShowsTheFaceUpTopAwayAndMeasuresTheOffset() {
        var script = Script()
        script.hold(2)
        #expect(script.estimator.isCalibrated)
        #expect(script.estimator.isStill)
        #expect(script.error < 1)
        expectClose(script.image(of: SIMD3(0, 0, 1)), SIMD3(0, 0, 1))   // face up
        expectClose(script.image(of: SIMD3(0, 1, 0)), SIMD3(0, 1, 0))   // top away from the viewer
        expectClose(script.estimator.offset, script.offset, within: 0.3)
        #expect(abs(script.estimator.turned) < 0.5)
    }

    @Test func stillUprightShowsTheFaceTowardTheViewer() {
        var script = Script(starting: Self.quaternion(degrees: 90, around: SIMD3(1, 0, 0)))
        script.hold(2)
        #expect(script.error < 1)
        expectClose(script.image(of: SIMD3(0, 1, 0)), SIMD3(0, 0, 1))    // top up
        expectClose(script.image(of: SIMD3(0, 0, 1)), SIMD3(0, -1, 0))   // face toward the viewer
    }

    @Test func anOffsetAtRestDoesntMakeTheFigureDrift() {
        var script = Script()
        script.offset = SIMD3(2, -1.5, 3)
        script.hold(60)
        // Without the offset removed, 3 °/s around z would have turned the figure by about 180°.
        #expect(abs(script.estimator.turned) < 1)
        #expect(script.error < 1)
        expectClose(script.estimator.offset, script.offset, within: 0.3)
    }

    /// A synthetic offset of several degrees per second at rest, as remotes show.
    @Test func aRealRemotesOffsetDoesntSpinTheFigure() {
        var script = Script()
        script.offset = SIMD3(-6.0, 5.0, 4.0)
        script.noise = 0.15
        // While the offset is being measured, the figure doesn't turn.
        script.hold(0.7)
        #expect(!script.estimator.isCalibrated)
        #expect(script.estimator.turned == 0)
        #expect(script.error < 0.5)
        script.hold(59.3)
        #expect(script.estimator.isCalibrated)
        #expect(abs(script.estimator.turned) < 1, "turned \(script.estimator.turned)")
        #expect(script.error < 1)
        expectClose(script.estimator.offset, script.offset, within: 0.2)
        // And a quarter turn afterwards is followed.
        script.rotate(around: SIMD3(0, 0, 1), degrees: 90, over: 0.6)
        script.hold(1)
        #expect(abs(script.estimator.turned - 90) < 3)
        #expect(script.error < 3)
    }

    @Test func untilTheOffsetIsMeasuredOnlyTheTiltIsFollowed() {
        var script = Script()
        script.offset = SIMD3(-6.0, 5.0, 4.0)
        // Moved from the start: never still, so the offset is unknown.
        script.rotate(around: SIMD3(1, 0, 0), degrees: 60, over: 1)
        #expect(!script.estimator.isCalibrated)
        #expect(script.estimator.attitude?.isCalibrated == false)
        #expect(script.estimator.turned == 0)
        let up = script.estimator.rotation!.inverse.act(SIMD3(0, 0, 1))
        expectClose(up, script.truth.inverse.act(SIMD3(0, 0, 1)), within: 0.08)
    }

    // MARK: Tilts and turns

    enum Tilt: String, CaseIterable {
        case left, right, forward, back

        /// The room axis and angle that tilt a remote lying flat, top away: left side down, right side down,
        /// top down (away from the viewer), top up.
        var rotation: (axis: SIMD3<Double>, degrees: Double) {
            switch self {
            case .left: (SIMD3(0, 1, 0), -60)
            case .right: (SIMD3(0, 1, 0), 60)
            case .forward: (SIMD3(1, 0, 0), -60)
            case .back: (SIMD3(1, 0, 0), 60)
            }
        }
    }

    @Test(arguments: Tilt.allCases)
    func tiltsFollowTheRemote(_ tilt: Tilt) {
        var script = Script()
        script.hold(1.5)
        script.rotate(around: tilt.rotation.axis, degrees: tilt.rotation.degrees, over: 1)
        #expect(script.error < 3, "right after the tilt")
        script.hold(1.5)
        #expect(script.error < 1.5)
        #expect(abs(script.estimator.turned) < 3, "a tilt isn't a turn")
        let up = script.estimator.rotation!.inverse.act(SIMD3(0, 0, 1))
        // Up, in the remote's axes, leans toward the side that rose.
        switch tilt {
        case .left: #expect(up.x > 0.8)
        case .right: #expect(up.x < -0.8)
        case .forward: #expect(up.y < -0.8)
        case .back: #expect(up.y > 0.8)
        }
    }

    @Test(arguments: [90.0, 180, 360, -90, -180, -360])
    func turnsOnATableFollowTheRemote(_ degrees: Double) {
        var script = Script()
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 0, 1), degrees: degrees, over: abs(degrees) / 180)
        script.hold(1)
        #expect(abs(script.estimator.turned - degrees) < 3, "turned \(script.estimator.turned)")
        #expect(script.error < 3)
        expectClose(script.image(of: SIMD3(0, 0, 1)), SIMD3(0, 0, 1))
    }

    @Test func turningOverShowsTheBack() {
        var script = Script()
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 1, 0), degrees: 180, over: 1)
        script.hold(1.5)
        #expect(script.error < 3)
        expectClose(script.image(of: SIMD3(0, 0, 1)), SIMD3(0, 0, -1), within: 0.06)   // face down
        expectClose(script.image(of: SIMD3(0, 1, 0)), SIMD3(0, 1, 0), within: 0.06)    // top still away
    }

    @Test func aTurnHeldUprightFollowsTheRemote() {
        var script = Script(starting: Self.quaternion(degrees: 90, around: SIMD3(1, 0, 0)))
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 0, 1), degrees: -90, over: 0.75)
        script.hold(1)
        #expect(abs(script.estimator.turned + 90) < 3)
        #expect(script.error < 3)
    }

    @Test func burstsAndLongStepsKeepTheAngle() {
        var script = Script()
        script.intervals = [0.001, 0.099, 0.001, 0.099, 0.002, 0.15, 0.02]
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 0, 1), degrees: 90, over: 0.8)
        script.hold(1)
        #expect(abs(script.estimator.turned - 90) < 4)
        #expect(script.error < 4)
    }

    @Test func shakingDoesntPullTheTiltAway() {
        var script = Script()
        script.hold(1.5)
        // The hand's own acceleration, far from 1 g: not taken for gravity.
        for step in 0..<20 {
            script.time += 0.05
            script.send(extraAcceleration: SIMD3(step.isMultiple(of: 2) ? 1.5 : -1.5, 0.8, 0.6))
        }
        #expect(script.error < 3)
    }

    // MARK: Reference

    @Test func resetMakesTheCurrentHeadingTheReference() {
        var script = Script()
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 0, 1), degrees: 90, over: 0.5)
        script.hold(0.5)
        #expect(abs(script.estimator.turned - 90) < 3)
        script.estimator.resetHeading()
        #expect(script.estimator.turned == 0)
        expectClose(script.image(of: SIMD3(0, 1, 0)), SIMD3(0, 1, 0))   // top away again
        expectClose(script.image(of: SIMD3(0, 0, 1)), SIMD3(0, 0, 1))   // tilt kept
        #expect(script.estimator.isCalibrated, "the offset stays")
    }

    @Test func resetWhileStandingTurnsTheFaceTowardTheViewer() {
        var script = Script(starting: Self.quaternion(degrees: 90, around: SIMD3(1, 0, 0)))
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 0, 1), degrees: 120, over: 0.7)
        script.hold(0.5)
        script.estimator.resetHeading()
        expectClose(script.image(of: SIMD3(0, 0, 1)), SIMD3(0, -1, 0), within: 0.05)
        expectClose(script.image(of: SIMD3(0, 1, 0)), SIMD3(0, 0, 1), within: 0.05)
    }

    @Test func headingConventionIsDefinedEverywhere() {
        for x in stride(from: -180.0, through: 180, by: 30) {
            for y in stride(from: -180.0, through: 180, by: 30) {
                let rotation = Self.quaternion(degrees: y, around: SIMD3(0, 1, 0)) * Self.quaternion(degrees: x, around: SIMD3(1, 0, 0))
                let heading = RemoteAttitudeEstimator.heading(of: rotation)
                #expect(heading.isFinite)
                let reset = RemoteAttitudeEstimator.removingHeading(from: rotation)
                #expect(abs(RemoteAttitudeEstimator.heading(of: reset)) < 0.01)
                // Only the heading changes: the tilt stays.
                expectClose(reset.inverse.act(SIMD3(0, 0, 1)), rotation.inverse.act(SIMD3(0, 0, 1)), within: 1e-9)
            }
        }
    }

    // MARK: Time steps

    @Test func invalidReadingsAndStepsAreIgnored() {
        var script = Script()
        script.hold(1.5)
        let before = script.estimator.rotation!.vector
        let now = ContinuousClock.now
        var estimator = script.estimator
        // Not finite: ignored.
        estimator.rotationRate(XRCMotionSample(value: XRCMotionVector(x: .nan, y: 0, z: 0), receivedAt: now))
        estimator.acceleration(XRCMotionSample(value: XRCMotionVector(x: .infinity, y: 0, z: 1), receivedAt: now))
        #expect(estimator.rotation!.vector == before)
        // Older than the previous reading: ignored, even turning fast.
        script.estimator.rotationRate(XRCMotionSample(value: XRCMotionVector(x: 0, y: 0, z: 500),
                                                      receivedAt: ContinuousClock.now.advanced(by: .seconds(-100))))
        #expect(abs(script.estimator.turned) < 0.5)
        #expect(script.error < 1)
    }

    @Test func aGapIsntIntegratedAndGravitySetsTheTiltAgain() {
        var script = Script()
        script.hold(1.5)
        // During half a second without readings, the remote was stood up.
        script.pause(0.5)
        script.truth = Self.quaternion(degrees: 90, around: SIMD3(1, 0, 0))
        script.send()
        #expect(script.estimator.interruptions == 1)
        #expect(script.error < 1, "gravity sets the tilt at once")
        #expect(script.estimator.restarts == 0)
    }

    @Test func aReconnectionStartsAgainFromGravity() {
        var script = Script()
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 0, 1), degrees: 90, over: 0.5)
        script.hold(0.5)
        // Disconnected for 5 s; the remote comes back lying flat, turned some other way.
        script.pause(5)
        script.truth = Self.quaternion(degrees: 30, around: SIMD3(0, 0, 1))
        script.send()
        #expect(script.estimator.restarts == 1)
        #expect(script.estimator.turned == 0)
        #expect(!script.estimator.isCalibrated, "the offset is measured again")
        expectClose(script.image(of: SIMD3(0, 1, 0)), SIMD3(0, 1, 0))   // the reference again
        script.hold(1.5)
        #expect(script.estimator.isCalibrated)
    }

    @Test func withoutTheGyroscopeOnlyTheTiltIsFollowed() {
        var script = Script()
        script.gyroscope = false
        script.hold(0.5)
        #expect(script.estimator.attitude?.followsTurns == false)
        script.truth = Self.quaternion(degrees: 90, around: SIMD3(1, 0, 0))
        script.hold(0.5)
        expectClose(script.image(of: SIMD3(0, 1, 0)), SIMD3(0, 0, 1), within: 0.02)
        expectClose(script.image(of: SIMD3(0, 0, 1)), SIMD3(0, -1, 0), within: 0.02)
        #expect(script.estimator.turned == 0)
    }

    @Test func aRestingOffsetChangeIsLearnedAgainAfterALongRest() {
        var script = Script()
        script.hold(1.5)
        #expect(script.estimator.isCalibrated)
        // The offset moves by 6 °/s (another remote within the restart gap, temperature): only a long rest
        // measures it again, then the figure stops drifting.
        script.offset += SIMD3(0, 0, 6)
        script.hold(4)
        let turned = script.estimator.turned
        script.hold(10)
        #expect(abs(script.estimator.turned - turned) < 1)
        expectClose(script.estimator.offset, script.offset, within: 0.5)
    }
}

/// The Motion tab's figure on XRCKit's real engine, with a virtual remote that turns.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MotionAttitudeIntegrationTests {
    @Test func aVirtualRemoteTurningOnATableTurnsTheFigure() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 200))
        // The Motion tab in use: its sensors run only then.
        model.activity.selectedTab = .motion
        model.activityChanged()
        await simulator.settle()
        model.motion.isAccelerometerOn = true
        model.motion.isGyroscopeOn = true
        await simulator.settle()
        virtual.startMotion(XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 90, for: .seconds(1)))
            .then(.steady(.init(acceleration: XRCMotionVector(x: 0, y: 0, z: 1)))))
        await simulator.advance(by: .milliseconds(1400))
        let attitude = try #require(model.motion.attitude)
        #expect(attitude.followsTurns)
        #expect(attitude.isCalibrated)
        await simulator.advance(by: .milliseconds(1700))
        let turned = try #require(model.motion.attitude?.turned)
        #expect(abs(turned - 90) < 5, "turned \(turned)")

        model.motion.resetOrientation()
        #expect(model.motion.attitude?.turned == 0)
        #expect(model.log.entries.contains { $0.title == "Orientation reset" })

        model.motion.isAccelerometerOn = false
        await simulator.settle()
        #expect(model.motion.attitude == nil, "no figure without the accelerometer")
        virtual.stopMotion()
        model.close()
    }
}
#endif
