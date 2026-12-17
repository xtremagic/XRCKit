import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

/// The orientation computed from accelerometer readings, without Bluetooth: readings every 50 ms, as with
/// firmware 2.1.x, in the remote's axes.
@Suite("Orientation")
struct OrientationTests {
    private let start = ContinuousClock.now
    private func time(_ index: Int) -> ContinuousClock.Instant { start + .milliseconds(50 * index) }

    /// Gravity tilted by `degrees` from face up toward the left side up.
    private func tilted(_ degrees: Double, magnitude: Double = 1) -> XRCMotionVector {
        let angle = degrees * .pi / 180
        return XRCMotionVector(x: -sin(angle), y: 0, z: cos(angle)) * magnitude
    }

    private func immediate() -> XRCOrientationSettings {
        var settings = XRCOrientationSettings()
        settings.minimumDuration = .zero
        return settings
    }

    /// Feeds `readings`, one every 50 ms from `first`, and returns the last orientation.
    @discardableResult
    private func feed(_ estimator: inout OrientationEstimator, _ readings: [XRCMotionVector], from first: Int = 0) -> XRCOrientation? {
        var last: XRCOrientation?
        for (offset, reading) in readings.enumerated() { last = estimator.update(reading, at: time(first + offset)) }
        return last
    }

    @Test("Each position at rest, with its angles",
          arguments: [
            (XRCOrientation.Position.faceUp, 0.0, 0.0 as Double?), (.faceDown, 0.0, 180.0), (.upright, 90.0, nil),
            (.upsideDown, -90.0, nil), (.leftSideUp, 0.0, 90.0), (.rightSideUp, 0.0, -90.0),
          ])
    func positions(_ position: XRCOrientation.Position, pitch: Double, roll: Double?) throws {
        var estimator = OrientationEstimator(settings: immediate())
        let axis = try #require(OrientationEstimator.axis(of: position))
        let orientation = try #require(feed(&estimator, [axis]))
        #expect(orientation.position == position)
        #expect(abs(orientation.pitch - pitch) < 0.001)
        if let roll {
            #expect(abs(abs(try #require(orientation.roll)) - abs(roll)) < 0.001)
            if abs(roll) < 179 { #expect(abs(try #require(orientation.roll) - roll) < 0.001) }
        } else {
            #expect(orientation.roll == nil)
        }
        #expect(abs(orientation.up.magnitude - 1) < 1e-9)
    }

    @Test("A bump doesn't lose a position kept within the exit angle")
    func bumpKeepsPosition() throws {
        var estimator = OrientationEstimator(settings: XRCOrientationSettings())
        // Face up, then tilted to 35°: kept, since it is within the 40° exit angle.
        feed(&estimator, Array(repeating: tilted(0), count: 6))
        feed(&estimator, Array(repeating: tilted(35), count: 10), from: 6)
        #expect(estimator.position == .faceUp)
        // One reading of 1.5 g (a tap on the table), then rest again at 35°, outside the 30° enter angle.
        feed(&estimator, [tilted(35, magnitude: 1.5)], from: 16)
        let after = try #require(feed(&estimator, Array(repeating: tilted(35), count: 20), from: 17))
        #expect(after.position == .faceUp)
    }

    @Test("Sensor axes: screen up is face up, screen down face down, as measured on an XRC with a screen")
    func axes() {
        // Chip: +1 g on Z with the screen up, −1 g with the screen against the table, +1 g on Y upright.
        #expect(MotionAxes.remoteAxes(from: XRCMotionVector(x: 0, y: 0, z: 1)) == OrientationEstimator.axis(of: .faceUp))
        #expect(MotionAxes.remoteAxes(from: XRCMotionVector(x: 0, y: 0, z: -1)) == OrientationEstimator.axis(of: .faceDown))
        #expect(MotionAxes.remoteAxes(from: XRCMotionVector(x: 0, y: 1, z: 0)) == OrientationEstimator.axis(of: .upright))
        // Right-handed chip axes: with the screen toward you and the top up, X points right.
        #expect(MotionAxes.remoteAxes(from: XRCMotionVector(x: 1, y: 0, z: 0)) == OrientationEstimator.axis(of: .rightSideUp))
        let any = XRCMotionVector(x: 0.1, y: -0.2, z: 0.3)
        #expect(MotionAxes.sensorAxes(from: MotionAxes.remoteAxes(from: any)) == any)
    }

    @Test("Raw chip readings give the positions, pitch and roll seen on the remote")
    func chipReadingsToOrientation() throws {
        func orientation(_ chip: XRCMotionVector) throws -> XRCOrientation {
            var estimator = OrientationEstimator(settings: XRCOrientationSettings())
            return try #require(feed(&estimator, Array(repeating: MotionAxes.remoteAxes(from: chip), count: 10)))
        }
        let screenUp = try orientation(XRCMotionVector(x: 0, y: 0, z: 1))
        #expect(screenUp.position == .faceUp)
        #expect(abs(screenUp.pitch) < 0.001)
        #expect(abs(try #require(screenUp.roll)) < 0.001)
        let screenDown = try orientation(XRCMotionVector(x: 0, y: 0, z: -1))
        #expect(screenDown.position == .faceDown)
        #expect(abs(abs(try #require(screenDown.roll)) - 180) < 0.001)
        let upright = try orientation(XRCMotionVector(x: 0, y: 1, z: 0))
        #expect(upright.position == .upright)
        #expect(abs(upright.pitch - 90) < 0.001)
        let upsideDown = try orientation(XRCMotionVector(x: 0, y: -1, z: 0))
        #expect(upsideDown.position == .upsideDown)
        #expect(abs(upsideDown.pitch + 90) < 0.001)
        let leftUp = try orientation(XRCMotionVector(x: -1, y: 0, z: 0))
        #expect(leftUp.position == .leftSideUp)
        #expect(abs(try #require(leftUp.roll) - 90) < 0.001)
        let rightUp = try orientation(XRCMotionVector(x: 1, y: 0, z: 0))
        #expect(rightUp.position == .rightSideUp)
        #expect(abs(try #require(rightUp.roll) + 90) < 0.001)
        // Top raised by 30°, screen up: positive pitch, as before the fix.
        let raised = try orientation(XRCMotionVector(x: 0, y: 0.5, z: 0.866))
        #expect(abs(raised.pitch - 30) < 0.1)
    }

    @Test("A position changes only after it has held for the minimum duration")
    func minimumDuration() throws {
        var estimator = OrientationEstimator(settings: XRCOrientationSettings())   // 200 ms
        let up = XRCMotionVector(x: 0, y: 0, z: 1)
        #expect(feed(&estimator, [up, up, up, up])?.position == .undetermined)   // 0 to 150 ms
        #expect(feed(&estimator, [up], from: 4)?.position == .faceUp)               // 200 ms
    }

    @Test("Intermediate positions: entered within 30°, kept until beyond 40°")
    func hysteresis() {
        var estimator = OrientationEstimator(settings: immediate())
        #expect(feed(&estimator, Array(repeating: tilted(35), count: 4))?.position == .undetermined)
        #expect(feed(&estimator, Array(repeating: tilted(25), count: 4), from: 4)?.position == .faceUp)
        #expect(feed(&estimator, Array(repeating: tilted(38), count: 4), from: 8)?.position == .faceUp)
        #expect(feed(&estimator, Array(repeating: tilted(45), count: 4), from: 12)?.position == .undetermined)
        #expect(feed(&estimator, Array(repeating: tilted(85), count: 6), from: 16)?.position == .leftSideUp)
    }

    @Test("Noise around a boundary doesn't make the position flicker")
    func noiseAtBoundary() {
        // Around the exit angle, mean inside: 34° and 42° in turn, every 50 ms. Smoothing keeps it within 40°.
        var estimator = OrientationEstimator(settings: XRCOrientationSettings())
        feed(&estimator, Array(repeating: tilted(10), count: 6))
        var positions: Set<XRCOrientation.Position> = []
        for index in 0..<40 {
            positions.insert(estimator.update(tilted(index.isMultiple(of: 2) ? 34 : 42), at: time(6 + index))?.position ?? .undetermined)
        }
        #expect(positions == [.faceUp])
        // Without smoothing, single readings beyond the exit angle: the minimum duration keeps the position.
        var settings = XRCOrientationSettings()
        settings.smoothing = 1
        var raw = OrientationEstimator(settings: settings)
        feed(&raw, Array(repeating: tilted(10), count: 6))
        positions = []
        for index in 0..<40 {
            positions.insert(raw.update(tilted(index % 3 == 0 ? 50 : 10), at: time(6 + index))?.position ?? .undetermined)
        }
        #expect(positions == [.faceUp])
        // Around the enter angle from outside: 28° and 32° in turn; the position is entered once and kept.
        var other = OrientationEstimator(settings: XRCOrientationSettings())
        var seen: [XRCOrientation.Position] = []
        for index in 0..<40 {
            let position = other.update(tilted(index.isMultiple(of: 2) ? 28 : 32), at: time(index))?.position ?? .undetermined
            if seen.last != position { seen.append(position) }
        }
        #expect(seen == [.undetermined, .faceUp])
    }

    @Test("A brief turn shorter than the minimum duration is ignored; a held one is taken")
    func rapidChanges() {
        var estimator = OrientationEstimator(settings: XRCOrientationSettings())
        let up = XRCMotionVector(x: 0, y: 0, z: 1)
        let down = XRCMotionVector(x: 0, y: 0, z: -1)
        feed(&estimator, Array(repeating: up, count: 6))
        #expect(feed(&estimator, [down, down], from: 6)?.position == .faceUp)                       // 100 ms
        #expect(feed(&estimator, Array(repeating: up, count: 6), from: 8)?.position == .faceUp)
        #expect(feed(&estimator, Array(repeating: down, count: 8), from: 14)?.position == .faceDown)   // 400 ms
    }

    @Test("Shaken or falling: undetermined after the minimum duration, never still")
    func motion() throws {
        var estimator = OrientationEstimator(settings: XRCOrientationSettings())
        feed(&estimator, Array(repeating: tilted(0), count: 8))
        // 1.6 g along the same direction: a push, not gravity.
        let pushed = try #require(feed(&estimator, Array(repeating: tilted(0, magnitude: 1.6), count: 5), from: 8))
        #expect(pushed.position == .undetermined)
        #expect(!pushed.isStill)
        // Free fall: no direction any more after smoothing; the last known one is kept for the angles.
        var falling = OrientationEstimator(settings: immediate())
        #expect(falling.update(.zero, at: time(0)) == nil)
        feed(&falling, Array(repeating: tilted(0), count: 3), from: 1)
        let fall = try #require(feed(&falling, Array(repeating: .zero, count: 6), from: 4))
        #expect(fall.position == .undetermined)
        #expect(abs(fall.up.z - 1) < 1e-9)
    }

    @Test("Still after 300 ms of steady readings close to 1 g; moving at the first different reading")
    func stillness() {
        var estimator = OrientationEstimator(settings: XRCOrientationSettings())
        let readings = Array(repeating: tilted(5), count: 6)            // 0 to 250 ms
        #expect(feed(&estimator, readings)?.isStill == false)
        #expect(feed(&estimator, [tilted(5)], from: 6)?.isStill == true)  // 300 ms after the first reading
        #expect(feed(&estimator, [tilted(15)], from: 7)?.isStill == false)
        // Small noise below the tolerance keeps it still.
        var noisy = OrientationEstimator(settings: XRCOrientationSettings())
        let jitter = (0..<12).map { tilted(5 + ($0.isMultiple(of: 2) ? 0.5 : -0.5)) }
        #expect(feed(&noisy, jitter)?.isStill == true)
    }

    @Test("Smoothing: a single outlier doesn't change the position")
    func outlier() {
        var estimator = OrientationEstimator(settings: immediate())
        feed(&estimator, Array(repeating: tilted(0), count: 4))
        #expect(feed(&estimator, [tilted(70)], from: 4)?.position == .faceUp)
    }

    @Test("Settings are kept in range")
    func settingsRange() {
        var settings = XRCOrientationSettings()
        settings.enterAngle = 50
        settings.exitAngle = 20
        settings.smoothing = 0
        settings.minimumDuration = .seconds(-1)
        let normalized = settings.normalized
        #expect(normalized.exitAngle == 50)
        #expect(normalized.smoothing > 0)
        #expect(normalized.minimumDuration == .zero)
        #expect(XRCOrientationSettings().normalized == XRCOrientationSettings())
    }

    @Test("Codec: three little-endian Float32; other sizes and non-finite values are refused")
    func codec() throws {
        let vector = XRCMotionVector(x: 0.5, y: -1.25, z: 2)
        let data = MotionCodec.encode(vector)
        #expect(data == Data([0, 0, 0, 0x3F, 0, 0, 0xA0, 0xBF, 0, 0, 0, 0x40]))
        #expect(MotionCodec.decode(data) == vector)
        #expect(MotionCodec.decode(data.dropLast()) == nil)
        #expect(MotionCodec.decode(data + Data([0])) == nil)
        #expect(MotionCodec.decode(Data()) == nil)
        var nan = data
        nan.replaceSubrange(0..<4, with: [0, 0, 0xC0, 0x7F])
        #expect(MotionCodec.decode(nan) == nil)
    }

    @Test("Rate: readings per second over the last two seconds")
    func rate() throws {
        var meter = RateMeter()
        #expect(meter.record(time(0)) == nil)
        var last: Double?
        for index in 1...60 { last = meter.record(time(index)) }
        #expect(abs(try #require(last) - 20) < 0.01)
        // After a pause, the old readings leave the window.
        #expect(meter.record(time(60) + .seconds(5)) == nil)
    }
}
