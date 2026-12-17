import Foundation
import Testing
import XRCKit
@testable import XRCDemo

/// The experimental relative orientation, on the same synthetic readings as the detector's tests.
struct RelativeOrientationTrackerTests {
    typealias Tracker = RelativeOrientationTracker

    /// Turns one after another, each `(angle clockwise, duration)`, with `pause` seconds still between them.
    static func turns(_ turns: [(clockwise: Double, duration: Double)], pause: Double = 0.6, offset: Double = 0,
                      up: XRCMotionVector = XRCMotionVector(x: 0, y: 0, z: 1)) -> [MotionRecording.Sample] {
        var samples: [MotionRecording.Sample] = []
        for turn in turns {
            let shift = (samples.last?.time ?? 0) + 0.05
            samples += RotationGestureDetectorTests.turn(angle: -turn.clockwise, duration: turn.duration, up: up,
                                                         offset: offset, start: pause, after: 0)
                .map { var sample = $0; sample.time += shift; return sample }
        }
        let shift = (samples.last?.time ?? 0) + 0.05
        samples += RotationGestureDetectorTests.turn(angle: 0, duration: 0.1, up: up, offset: offset, start: pause,
                                                     after: pause)
            .map { var sample = $0; sample.time += shift; return sample }
        return samples
    }

    static func angle(_ samples: [MotionRecording.Sample]) -> Double {
        Tracker.replay(samples).last?.angle ?? .nan
    }

    @Test func theNeedleKeepsTheOrientationBetweenGestures() {
        // A sequence of turns: right 90, left 90, left 90, right 180.
        let steps: [(Double, Double)] = [(90, 0.4), (-90, 0.4), (-90, 0.4), (180, 0.6)]
        let expected: [Double] = [90, 0, -90, 90]
        for count in 1...steps.count {
            let angle = Self.angle(Self.turns(Array(steps.prefix(count))))
            #expect(abs(Tracker.wrapped(angle) - expected[count - 1]) < 6, "after \(count) turns: \(angle)")
        }
    }

    @Test func smallTurnsAndTurnsDuringTheDetectorsPauseAreFollowed() {
        // 30° turns make no event.
        let small = Self.turns([(30, 0.3), (30, 0.3)])
        #expect(RotationGestureDetectorTests.events(RotationGestureDetector.replay(small, settings: .init())).isEmpty)
        #expect(abs(Self.angle(small) - 60) < 5)
        // A second turn right after an event, within the detector's 0.4 s pause: no second event.
        let quick = Self.turns([(90, 0.4), (60, 0.25)], pause: 0.05)
        #expect(RotationGestureDetectorTests.events(RotationGestureDetector.replay(quick, settings: .init())).count == 1)
        #expect(abs(Self.angle(quick) - 150) < 10)
    }

    @Test func goingPast180AndAroundIsContinuous() {
        let angles = Tracker.replay(Self.turns([(90, 0.4), (90, 0.4), (90, 0.4), (90, 0.4)])).map(\.angle)
        // Never jumps between readings, and a full turn ends near 0 wrapped.
        let steps = zip(angles, angles.dropFirst()).map { abs($1 - $0) }
        #expect((steps.max() ?? 0) < 30)
        #expect(abs((angles.last ?? 0) - 360) < 15)
        #expect(abs(Tracker.wrapped(angles.last ?? 0)) < 15)
    }

    @Test func atRestTheOffsetDoesntMakeTheNeedleDrift() {
        // A gyroscope reading 3 °/s around the vertical at rest, for 10 s.
        let still = RotationGestureDetectorTests.turn(angle: 0, duration: 0.1, offset: 3, start: 0, after: 10)
        let angles = Tracker.replay(still)
        let atFive = angles.last { $0.time <= 5 }?.angle ?? .nan
        let atTen = angles.last?.angle ?? .nan
        #expect(abs(atTen) < 3)
        #expect(abs(atTen - atFive) < 0.1)
    }

    @Test func screenDownASpinSeenFromAboveKeepsItsSign() {
        let down = XRCMotionVector(x: 0, y: 0, z: -1)
        // The detector's helper takes the speed around z; screen down, +z points to the ground.
        let samples = RotationGestureDetectorTests.turn(angle: 90, duration: 0.4, up: down)
        #expect(abs(Self.angle(samples) - 90) < 6)
    }

    @Test func resetMakesTheCurrentPositionTheReference() {
        var tracker = Tracker()
        for sample in Self.turns([(90, 0.4)]) {
            switch sample.sensor {
            case .accelerometer: tracker.acceleration(sample.value)
            case .gyroscope: tracker.rotationRate(sample.value, at: sample.time)
            }
        }
        #expect(abs(tracker.angle - 90) < 6)
        tracker.reset()
        #expect(tracker.angle == 0 && tracker.orientation == 0)
    }

    @Test func aGapIsCountedAndNotIntegrated() {
        var tracker = Tracker()
        tracker.rotationRate(XRCMotionVector(x: 0, y: 0, z: -100), at: 0)
        tracker.rotationRate(XRCMotionVector(x: 0, y: 0, z: -100), at: 1)
        #expect(tracker.interruptions == 1)
        #expect(tracker.angle == 0)
        tracker.rotationRate(XRCMotionVector(x: 0, y: 0, z: -100), at: 1.1)
        #expect(abs(tracker.angle - 10) < 0.001)
    }

    @Test(arguments: [(359.0, -1.0), (180, 180), (-180, 180), (540, 180), (-90, -90), (720, 0), (-361, -1)])
    func wrapping(_ degrees: Double, _ expected: Double) {
        #expect(abs(Tracker.wrapped(degrees) - expected) < 1e-9)
    }
}
