import Foundation
import XRCKit

/// Readings a virtual remote's motion sensors produce over time, in the remote's axes: acceleration in g
/// (at rest, 1 g pointing away from the ground) and rotation rate in degrees per second.
///
/// Scenarios are pure functions of time and, for noise and shakes, of a seed: the same scenario always
/// gives the same readings. Play one with ``XRCVirtualRemote/startMotion(_:)``.
///
/// ```swift
/// remote.startMotion(.position(.faceUp, for: .seconds(1))
///     .then(.tilt(towards: .left, degrees: 60, over: .seconds(2)))
///     .then(.shake(for: .milliseconds(500), seed: 7)))
/// ```
public struct XRCMotionScenario: Sendable {
    /// One reading.
    public struct Reading: Hashable, Sendable {
        public var acceleration: XRCMotionVector
        public var rotationRate: XRCMotionVector

        public init(acceleration: XRCMotionVector, rotationRate: XRCMotionVector = .init(x: 0, y: 0, z: 0)) {
            self.acceleration = acceleration
            self.rotationRate = rotationRate
        }
    }

    /// A side of the remote, for tilts.
    public enum Side: Hashable, Sendable {
        case left, right
    }

    /// How long the scenario lasts; `nil` until stopped.
    public let duration: Duration?
    private let sample: @Sendable (Duration) -> Reading

    /// A scenario from a function of the time elapsed since its start.
    public init(duration: Duration?, reading: @escaping @Sendable (Duration) -> Reading) {
        self.duration = duration
        self.sample = reading
    }

    /// The reading `time` after the start (the last one once the scenario is over).
    public func reading(at time: Duration) -> Reading {
        if let duration, time > duration { return sample(duration) }
        return sample(max(time, .zero))
    }

    // MARK: Building blocks

    /// The same readings throughout.
    public static func steady(_ reading: Reading, for duration: Duration? = nil) -> XRCMotionScenario {
        XRCMotionScenario(duration: duration) { _ in reading }
    }

    /// At rest in `position`: 1 g away from the ground, no rotation.
    public static func position(_ position: XRCOrientation.Position, for duration: Duration? = nil) -> XRCMotionScenario {
        steady(Reading(acceleration: up(position)), for: duration)
    }

    /// Lying face up, still.
    public static func flat(for duration: Duration? = nil) -> XRCMotionScenario { position(.faceUp, for: duration) }

    /// Lying face down (turned over), still.
    public static func turnedOver(for duration: Duration? = nil) -> XRCMotionScenario { position(.faceDown, for: duration) }

    /// Still in `position`: an alias of ``position(_:for:)`` that reads well in sequences.
    public static func still(_ position: XRCOrientation.Position = .faceUp, for duration: Duration) -> XRCMotionScenario {
        self.position(position, for: duration)
    }

    /// From lying face up, rolls `degrees` towards `side` at a steady rate (the side goes down), then stays.
    public static func tilt(towards side: Side, degrees: Double, over duration: Duration) -> XRCMotionScenario {
        turn(from: up(.faceUp), around: XRCMotionVector(x: 0, y: side == .left ? -1 : 1, z: 0), degrees: degrees, over: duration)
    }

    /// A steady change of orientation from one resting position to another, along the shortest rotation.
    public static func change(from start: XRCOrientation.Position, to end: XRCOrientation.Position,
                              over duration: Duration) -> XRCMotionScenario {
        let a = up(start), b = up(end)
        let angle = acos(max(-1, min(1, dot(a, b)))) * 180 / .pi
        var axis = cross(a, b)
        if length(axis) < 1e-9 {
            // Opposite positions: any perpendicular axis.
            axis = abs(a.x) < 0.9 ? cross(a, XRCMotionVector(x: 1, y: 0, z: 0)) : cross(a, XRCMotionVector(x: 0, y: 1, z: 0))
        }
        // `up` is expressed in the remote's axes: turning the remote by +θ turns `up` by −θ.
        return turn(from: a, around: scaled(axis, by: -1), degrees: angle, over: duration)
    }

    /// Spins around `axis` (in the remote's axes) at `degreesPerSecond`, starting face up.
    public static func rotation(around axis: XRCMotionVector, degreesPerSecond: Double, for duration: Duration) -> XRCMotionScenario {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return turn(from: up(.faceUp), around: axis, degrees: degreesPerSecond * seconds, over: duration)
    }

    /// Shaken: strong, irregular accelerations (up to `strength` g) and rotations around a face-up
    /// position, reproducible from `seed`.
    public static func shake(for duration: Duration, strength: Double = 2, seed: UInt64 = 1) -> XRCMotionScenario {
        XRCMotionScenario(duration: duration) { time in
            let step = UInt64(max(0, milliseconds(time)) / 10)
            var generator = SeededGenerator(seed: seed &+ step &* 0x9E37_79B9_7F4A_7C15)
            func value(_ range: Double) -> Double { Double.random(in: -range...range, using: &generator) }
            return Reading(acceleration: XRCMotionVector(x: value(strength), y: value(strength), z: 1 + value(strength)),
                           rotationRate: XRCMotionVector(x: value(400), y: value(400), z: value(400)))
        }
    }

    // MARK: Combining

    /// This scenario, then `next` (which starts when this one ends; this one needs a duration).
    public func then(_ next: XRCMotionScenario) -> XRCMotionScenario {
        guard let first = duration else { return self }
        let total = next.duration.map { first + $0 }
        let current = self
        return XRCMotionScenario(duration: total) { time in
            time <= first ? current.reading(at: time) : next.reading(at: time - first)
        }
    }

    /// Adds sensor noise: up to `acceleration` g and `rotationRate` degrees per second on each axis,
    /// reproducible from `seed`.
    public func noise(acceleration: Double = 0.01, rotationRate: Double = 0.5, seed: UInt64 = 1) -> XRCMotionScenario {
        let current = self
        return XRCMotionScenario(duration: duration) { time in
            var reading = current.reading(at: time)
            var generator = SeededGenerator(seed: seed &+ UInt64(max(0, Self.milliseconds(time))) &* 0xBF58_476D_1CE4_E5B9)
            func value(_ range: Double) -> Double { range == 0 ? 0 : Double.random(in: -range...range, using: &generator) }
            reading.acceleration = XRCMotionVector(x: reading.acceleration.x + value(acceleration),
                                                   y: reading.acceleration.y + value(acceleration),
                                                   z: reading.acceleration.z + value(acceleration))
            reading.rotationRate = XRCMotionVector(x: reading.rotationRate.x + value(rotationRate),
                                                   y: reading.rotationRate.y + value(rotationRate),
                                                   z: reading.rotationRate.z + value(rotationRate))
            return reading
        }
    }

    // MARK: Geometry

    /// The direction away from the ground in the remote's axes (x to its right, y to its top, z out of its
    /// face), when it rests in `position`. Undetermined is taken as face up.
    public static func up(_ position: XRCOrientation.Position) -> XRCMotionVector {
        switch position {
        case .faceDown: XRCMotionVector(x: 0, y: 0, z: -1)
        case .upright: XRCMotionVector(x: 0, y: 1, z: 0)
        case .upsideDown: XRCMotionVector(x: 0, y: -1, z: 0)
        case .leftSideUp: XRCMotionVector(x: -1, y: 0, z: 0)
        case .rightSideUp: XRCMotionVector(x: 1, y: 0, z: 0)
        default: XRCMotionVector(x: 0, y: 0, z: 1)
        }
    }

    /// Turns the remote by `degrees` around `axis` at a steady rate: the gyroscope reads that rate, the
    /// accelerometer reads `start` turned the opposite way (gravity seen from the remote).
    private static func turn(from start: XRCMotionVector, around axis: XRCMotionVector, degrees: Double,
                             over duration: Duration) -> XRCMotionScenario {
        let unit = normalized(axis)
        let total = max(milliseconds(duration), 1)
        let rate = degrees / (total / 1000)
        return XRCMotionScenario(duration: duration) { time in
            let elapsed = min(max(milliseconds(time), 0), total)
            let angle = -degrees * elapsed / total * .pi / 180
            let gravity = rotate(start, around: unit, by: angle)
            let spinning = elapsed < total
            return Reading(acceleration: gravity, rotationRate: spinning ? scaled(unit, by: rate) : XRCMotionVector(x: 0, y: 0, z: 0))
        }
    }

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    private static func dot(_ a: XRCMotionVector, _ b: XRCMotionVector) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
    private static func cross(_ a: XRCMotionVector, _ b: XRCMotionVector) -> XRCMotionVector {
        XRCMotionVector(x: a.y * b.z - a.z * b.y, y: a.z * b.x - a.x * b.z, z: a.x * b.y - a.y * b.x)
    }
    private static func length(_ a: XRCMotionVector) -> Double { dot(a, a).squareRoot() }
    private static func scaled(_ a: XRCMotionVector, by k: Double) -> XRCMotionVector { XRCMotionVector(x: a.x * k, y: a.y * k, z: a.z * k) }
    private static func normalized(_ a: XRCMotionVector) -> XRCMotionVector {
        let l = length(a)
        return l == 0 ? XRCMotionVector(x: 0, y: 0, z: 1) : scaled(a, by: 1 / l)
    }

    /// Rodrigues' rotation of `v` around the unit vector `k`.
    private static func rotate(_ v: XRCMotionVector, around k: XRCMotionVector, by angle: Double) -> XRCMotionVector {
        let c = cos(angle), s = sin(angle)
        let kv = cross(k, v), kdv = dot(k, v)
        return XRCMotionVector(x: v.x * c + kv.x * s + k.x * kdv * (1 - c),
                               y: v.y * c + kv.y * s + k.y * kdv * (1 - c),
                               z: v.z * c + kv.z * s + k.z * kdv * (1 - c))
    }
}

/// SplitMix64: a small deterministic generator, the same on every platform.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
