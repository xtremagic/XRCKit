import Foundation
import Testing
@testable import XRCKit

/// Turn recognition and relative rotation on scripted readings, about 20 of each sensor per second like a
/// real remote, with a synthetic gyroscope offset at rest of several degrees per second.
@Suite("Turns")
struct TurnTests {
    /// A synthetic gyroscope offset at rest, °/s, in the remote's axes: several degrees per second, as MEMS
    /// gyroscopes typically show.
    static let offset = XRCMotionVector(x: -5.5, y: 6.0, z: -3.0)
    static let interval = 0.05

    /// Readings of a remote lying face up: `rate(t)` is its rotation speed around the vertical, °/s, positive
    /// clockwise seen from above, for `seconds`.
    static func readings(_ seconds: Double, offset: XRCMotionVector = offset,
                         tilt: (Double) -> Double = { _ in 0 },
                         rate: (Double) -> Double) -> [(sensor: Bool, sample: XRCMotionSample)] {
        let origin = ContinuousClock.now
        var result: [(Bool, XRCMotionSample)] = []
        var t = 0.0
        while t <= seconds {
            let at = origin.advanced(by: .milliseconds(Int((t * 1000).rounded())))
            result.append((false, XRCMotionSample(value: XRCMotionVector(x: 0, y: 0, z: 1), receivedAt: at)))
            // Clockwise seen from above is negative around +Z (up, face up).
            let gyro = XRCMotionVector(x: offset.x + tilt(t), y: offset.y, z: offset.z - rate(t))
            result.append((true, XRCMotionSample(value: gyro, receivedAt: at.advanced(by: .milliseconds(5)))))
            t += interval
        }
        return result
    }

    /// A turn of `degrees` (negative: counterclockwise) over `duration`, half-sine speed, after `before` s still.
    static func turn(_ degrees: Double, over duration: Double, before: Double = 1.5, after: Double = 1.5) -> (Double) -> Double {
        { t in
            let u = t - before
            guard u >= 0, u <= duration else { return 0 }
            return degrees * .pi / (2 * duration) * sin(.pi * u / duration)
        }
    }

    static func detect(_ readings: [(sensor: Bool, sample: XRCMotionSample)],
                       _ settings: XRCTurnSettings = .standard) -> [XRCTurn] {
        var detector = XRCTurnDetector(settings: settings)
        var turns: [XRCTurn] = []
        for (gyroscope, sample) in readings {
            if gyroscope {
                if let turn = detector.rotationRate(sample) { turns.append(turn) }
            } else {
                detector.acceleration(sample)
            }
        }
        return turns
    }

    @Test("A quarter turn clockwise and a half turn counterclockwise, once each", arguments: [
        (90.0, 1.2, XRCTurn.Direction.clockwise, XRCTurn.Size.quarter),
        (-180.0, 1.8, .counterclockwise, .half),
        (90.0, 2.6, .clockwise, .quarter),   // slow: peak about 54 °/s
    ])
    func quarterAndHalf(_ degrees: Double, _ duration: Double, _ direction: XRCTurn.Direction, _ size: XRCTurn.Size) {
        for settings in [XRCTurnSettings.standard, .strict, .sensitive] {
            let turns = Self.detect(Self.readings(5, rate: Self.turn(degrees, over: duration)), settings)
            #expect(turns.count == 1)
            let turn = turns.first
            #expect(turn?.direction == direction)
            #expect(turn?.size == size)
            #expect(abs((turn?.angle ?? 0) - abs(degrees)) < 8)
            #expect(turn.map { $0.startedAt < $0.endedAt } == true)
        }
    }

    @Test("A 30° twist: reported by Sensitive only")
    func smallTurn() {
        let readings = Self.readings(4, rate: Self.turn(-30, over: 0.8))
        #expect(Self.detect(readings, .standard).isEmpty)
        #expect(Self.detect(readings, .strict).isEmpty)
        let turns = Self.detect(readings, .sensitive)
        #expect(turns.count == 1)
        #expect(turns.first?.direction == .counterclockwise)
        #expect(turns.first?.size == .other)
    }

    @Test("Still, or tilted rather than turned: nothing")
    func noTurn() {
        for settings in [XRCTurnSettings.standard, .strict, .sensitive] {
            #expect(Self.detect(Self.readings(10) { _ in 0 }, settings).isEmpty)
            // A roll at 150 °/s with a little vertical rotation: not flat.
            let rolled = Self.readings(4, tilt: { t in t > 1 && t < 2 ? 150 : 0 },
                                       rate: { t in t > 1 && t < 2 ? 40 : 0 })
            #expect(Self.detect(rolled, settings).isEmpty)
        }
    }

    @Test("Turn sizes")
    func sizes() {
        #expect(XRCTurn.Size(angle: 59) == .other)
        #expect(XRCTurn.Size(angle: 60) == .quarter)
        #expect(XRCTurn.Size(angle: 135) == .half)
        #expect(XRCTurn.Size(angle: 270) == .other)
        #expect(XRCTurnSettings() == .standard)
    }

    @Test("Relative rotation: the offset is measured at rest, then a quarter turn reads 90° and stays there")
    func tracker() {
        var tracker = XRCRotationTracker()
        var uncompensated = 0.0
        let readings = Self.readings(65, rate: Self.turn(90, over: 1.2, before: 2))
        var calibratedAt: Double?
        var previous: ContinuousClock.Instant?
        let origin = readings[0].sample.receivedAt
        for (gyroscope, sample) in readings {
            guard gyroscope else { tracker.acceleration(sample); continue }
            if let previous { uncompensated += -sample.value.z * Double((sample.receivedAt - previous).components.attoseconds) / 1e18 }
            previous = sample.receivedAt
            tracker.rotationRate(sample)
            let t = XRCTurnDetector.seconds(origin.duration(to: sample.receivedAt))
            if calibratedAt == nil, tracker.isCalibrated {
                calibratedAt = t
                tracker.reset()
            }
        }
        #expect((calibratedAt ?? 99) < 1.6)
        // 90° plus at most a degree of drift over a minute.
        #expect(abs(tracker.angle - 90) < 1.5)
        #expect(tracker.isStill)
        #expect(tracker.interruptions == 0)
        // Without the offset, the same readings drift by 3 °/s.
        #expect(uncompensated > 90 + 150)
    }

    @Test("Wrapped orientation")
    func wrapped() {
        var tracker = XRCRotationTracker()
        let readings = Self.readings(8, offset: .zero, rate: Self.turn(-270, over: 2))
        for (gyroscope, sample) in readings {
            if gyroscope { tracker.rotationRate(sample) } else { tracker.acceleration(sample) }
        }
        #expect(abs(tracker.angle + 270) < 3)
        #expect(abs(tracker.orientation - 90) < 3)
    }
}
