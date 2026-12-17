import Foundation

/// A turn of the remote around the vertical, recognized by ``XRCTurnDetector``.
///
/// **Experimental.** Turn recognition may change in any 0.x release: its thresholds come from one calibration
/// campaign on one remote. See <doc:DetectingTurns>.
public struct XRCTurn: Hashable, Sendable, CustomStringConvertible {
    /// The direction of a turn, seen from above.
    public enum Direction: Hashable, Sendable, CustomStringConvertible {
        case clockwise
        case counterclockwise

        public var description: String { self == .clockwise ? "clockwise" : "counterclockwise" }
    }

    /// The size of a turn, from its angle.
    public enum Size: Hashable, Sendable, CustomStringConvertible {
        /// 60° to less than 135°.
        case quarter
        /// 135° to less than 270°.
        case half
        /// Any other angle the detector's settings accept.
        case other

        public init(angle: Double) {
            switch angle {
            case 60..<135: self = .quarter
            case 135..<270: self = .half
            default: self = .other
            }
        }

        public var description: String {
            switch self {
            case .quarter: "quarter"
            case .half: "half"
            case .other: "other"
            }
        }
    }

    public let direction: Direction
    /// The angle turned, in degrees, positive. An estimate from the gyroscope: a few degrees off.
    public let angle: Double
    /// When the turn started and ended, from the readings' reception times.
    public let startedAt: ContinuousClock.Instant
    public let endedAt: ContinuousClock.Instant
    /// The highest rotation speed around the vertical during the turn, in degrees per second.
    public let peakRate: Double
    /// The share of the rotation that was around the vertical, from 0 to 1: close to 1 for a turn made flat.
    public let flatness: Double

    public init(direction: Direction, angle: Double, startedAt: ContinuousClock.Instant,
                endedAt: ContinuousClock.Instant, peakRate: Double, flatness: Double) {
        self.direction = direction
        self.angle = angle
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.peakRate = peakRate
        self.flatness = flatness
    }

    public var size: Size { Size(angle: angle) }
    public var duration: Duration { startedAt.duration(to: endedAt) }

    public var description: String {
        "\(size) turn \(direction), \(Int(angle.rounded()))°"
    }
}

/// The thresholds of ``XRCTurnDetector``.
///
/// **Experimental.** Start from a preset: ``standard`` (the default), ``sensitive`` or ``strict``. The presets
/// come from a calibration campaign of 53 recorded gestures on one remote (firmware 2.1.2, about 19 gyroscope
/// readings per second); they haven't been validated independently yet, and may change.
public struct XRCTurnSettings: Hashable, Sendable {
    /// A turn starts when the rotation speed around the vertical exceeds this, in degrees per second.
    public var startRate: Double
    /// It ends when the speed stays below this for ``endHold``, in degrees per second.
    public var endRate: Double
    /// How long the speed must stay below ``endRate`` to end a turn. Each turn is reported this long after
    /// the remote stops.
    public var endHold: Duration
    /// The smallest angle reported, in degrees.
    public var minimumAngle: Double
    /// The turn's peak speed must reach this, in degrees per second.
    public var minimumPeakRate: Double
    /// The shortest and longest turns reported.
    public var minimumDuration: Duration
    public var maximumDuration: Duration
    /// The share of the rotation that must be around the vertical, from 0 to 1: rejects tilts, wrist rolls and
    /// handling.
    public var minimumFlatness: Double
    /// After a turn, how long no new turn starts: the hand's way back doesn't count.
    public var refractory: Duration
    /// A gap between readings longer than this interrupts a turn: the angle would be a guess.
    public var maximumGap: Duration

    /// Quarter and half turns, ignoring small twists and ordinary handling. Calibration (47 usable gestures):
    /// every quarter and half turn recognized, no turn in the wrong direction, no false trigger.
    public static let standard = XRCTurnSettings(
        startRate: 30, endRate: 12.5, endHold: .milliseconds(100), minimumAngle: 60, minimumPeakRate: 40,
        minimumDuration: .milliseconds(200), maximumDuration: .seconds(4), minimumFlatness: 0.85)

    /// Like ``standard``, with larger margins against handling: rejects turns made less flat or smaller than
    /// 70°, and reports each turn about 50 ms later.
    public static let strict = XRCTurnSettings(
        startRate: 30, endRate: 12.5, endHold: .milliseconds(150), minimumAngle: 70, minimumPeakRate: 50,
        minimumDuration: .milliseconds(300), maximumDuration: .seconds(4), minimumFlatness: 0.9)

    /// Also reports small turns, from 20°. Calibration: about half of the 30° turns recognized (turns made
    /// with pauses are missed), every quarter and half turn, one double report in 47 gestures.
    public static let sensitive = XRCTurnSettings(
        startRate: 15, endRate: 10, endHold: .milliseconds(100), minimumAngle: 20, minimumPeakRate: 20,
        minimumDuration: .milliseconds(200), maximumDuration: .seconds(4), minimumFlatness: 0.8)

    /// The ``standard`` settings.
    public init() {
        self = .standard
    }

    public init(startRate: Double, endRate: Double, endHold: Duration, minimumAngle: Double,
                minimumPeakRate: Double, minimumDuration: Duration, maximumDuration: Duration,
                minimumFlatness: Double, refractory: Duration = .milliseconds(400),
                maximumGap: Duration = .milliseconds(300)) {
        self.startRate = startRate
        self.endRate = endRate
        self.endHold = endHold
        self.minimumAngle = minimumAngle
        self.minimumPeakRate = minimumPeakRate
        self.minimumDuration = minimumDuration
        self.maximumDuration = maximumDuration
        self.minimumFlatness = minimumFlatness
        self.refractory = refractory
        self.maximumGap = maximumGap
    }
}

/// Recognizes turns of the remote around the vertical, flat on a table or held level, from its accelerometer
/// and gyroscope readings.
///
/// **Experimental.** See <doc:DetectingTurns>. Most apps use ``XRCMotion/turns(settings:)``; use the detector
/// directly to process recorded readings or readings you already receive. Feed it every reading of both
/// sensors in the order they arrive:
///
/// ```swift
/// var detector = XRCTurnDetector()
/// detector.acceleration(sample)                       // accelerometer readings
/// if let turn = detector.rotationRate(sample) { … }   // gyroscope readings
/// ```
///
/// Pure and driven by the readings' times: the same readings always give the same turns.
public struct XRCTurnDetector: Sendable {
    public var settings: XRCTurnSettings

    private var rates = VerticalRate()
    private var origin: ContinuousClock.Instant?
    private var gesture: Gesture?
    private var previous: (time: Double, vertical: Double, total: Double)?
    private var refractoryUntil = -Double.infinity

    private struct Gesture {
        var clockwise: Bool
        var start: Double
        /// Signed, degrees, positive counterclockwise.
        var angle: Double
        var peakRate: Double
        var vertical: Double
        var total: Double
        var quietSince: Double?
        var flatness: Double { total > 0 ? vertical / total : 0 }
    }

    public init(settings: XRCTurnSettings = .standard) {
        self.settings = settings
    }

    /// Takes an accelerometer reading: it tells where the ground is.
    public mutating func acceleration(_ sample: XRCMotionSample) {
        rates.acceleration(sample.value)
    }

    /// Takes a gyroscope reading. Returns the turn that it completes, if any.
    public mutating func rotationRate(_ sample: XRCMotionSample) -> XRCTurn? {
        let origin = self.origin ?? sample.receivedAt
        self.origin = origin
        let time = Self.seconds(origin.duration(to: sample.receivedAt))
        let s = settings
        let maximumGap = Self.seconds(s.maximumGap)
        let reading = rates.rotationRate(sample.value, at: time, learnsBias: gesture == nil)
        let vertical = reading.vertical
        let total = reading.total
        defer { previous = (time, vertical, total) }

        if var current = gesture, let previous {
            let gap = time - previous.time
            if gap > maximumGap {
                gesture = nil
                return nil
            }
            current.angle += (previous.vertical + vertical) / 2 * gap
            current.vertical += (abs(previous.vertical) + abs(vertical)) / 2 * gap
            current.total += (previous.total + total) / 2 * gap
            let reversed = (vertical < 0) != current.clockwise && abs(vertical) >= s.endRate
            if abs(vertical) < s.endRate || reversed {
                if current.quietSince == nil { current.quietSince = previous.time }
            } else {
                current.quietSince = nil
                current.peakRate = max(current.peakRate, abs(vertical))
            }
            gesture = current
            if reversed || (current.quietSince.map { time - $0 >= Self.seconds(s.endHold) } ?? false)
                || time - current.start > Self.seconds(s.maximumDuration) {
                gesture = nil
                return finish(current, at: current.quietSince ?? time, origin: origin)
            }
            return nil
        }

        guard abs(vertical) >= s.startRate, time >= refractoryUntil else { return nil }
        // The turn began at the previous reading, still below the threshold: count from there.
        let start = previous.map { time - $0.time <= maximumGap ? $0.time : time } ?? time
        var new = Gesture(clockwise: vertical < 0, start: start, angle: 0, peakRate: abs(vertical), vertical: 0,
                          total: 0)
        if let previous, previous.time == start {
            let gap = time - start
            new.angle = (previous.vertical + vertical) / 2 * gap
            new.vertical = (abs(previous.vertical) + abs(vertical)) / 2 * gap
            new.total = (previous.total + total) / 2 * gap
        }
        gesture = new
        return nil
    }

    private mutating func finish(_ gesture: Gesture, at end: Double, origin: ContinuousClock.Instant) -> XRCTurn? {
        let s = settings
        let angle = abs(gesture.angle)
        let duration = end - gesture.start
        guard duration <= Self.seconds(s.maximumDuration), duration >= Self.seconds(s.minimumDuration),
              gesture.flatness >= s.minimumFlatness, gesture.peakRate >= s.minimumPeakRate,
              angle >= s.minimumAngle else { return nil }
        refractoryUntil = end + Self.seconds(s.refractory)
        return XRCTurn(direction: gesture.clockwise ? .clockwise : .counterclockwise, angle: angle,
                       startedAt: origin.advanced(by: .seconds(gesture.start)),
                       endedAt: origin.advanced(by: .seconds(end)), peakRate: gesture.peakRate,
                       flatness: gesture.flatness)
    }

    static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// The rotation speed around the vertical: the gyroscope's reading projected on the up direction given by the
/// accelerometer, with the gyroscope's offset at rest removed once learned.
struct VerticalRate: Sendable {
    struct Reading {
        /// Around the vertical, offset removed, °/s, positive counterclockwise seen from above.
        var vertical: Double
        /// The reading's magnitude on all three axes, offset included, °/s.
        var total: Double
    }

    /// Below this total speed, in °/s, the remote may be still.
    static let stillRate: Double = 8
    /// Seconds below ``stillRate`` before the offset is learned.
    static let stillTime: Double = 0.5

    private(set) var up = XRCMotionVector(x: 0, y: 0, z: 1)
    private(set) var hasGravity = false
    private(set) var bias: Double = 0
    private var stillSince: Double?

    mutating func acceleration(_ value: XRCMotionVector) {
        let length = value.magnitude
        // Only readings close to 1 g tell where the ground is; a turn adds its own acceleration.
        guard abs(length - 1) < 0.25 else { return }
        let unit = XRCMotionVector(x: value.x / length, y: value.y / length, z: value.z / length)
        if hasGravity {
            let mixed = XRCMotionVector(x: up.x * 0.8 + unit.x * 0.2, y: up.y * 0.8 + unit.y * 0.2,
                                        z: up.z * 0.8 + unit.z * 0.2)
            let m = mixed.magnitude
            if m > 0.1 { up = XRCMotionVector(x: mixed.x / m, y: mixed.y / m, z: mixed.z / m) }
        } else {
            up = unit
            hasGravity = true
        }
    }

    mutating func setBias(_ value: Double) {
        bias = value
    }

    mutating func rotationRate(_ value: XRCMotionVector, at time: Double, learnsBias: Bool) -> Reading {
        let raw = value.x * up.x + value.y * up.y + value.z * up.z
        let total = value.magnitude
        if learnsBias, total < Self.stillRate {
            if stillSince == nil { stillSince = time }
            if let stillSince, time - stillSince >= Self.stillTime { bias += (raw - bias) * 0.05 }
        } else {
            stillSince = nil
        }
        return Reading(vertical: raw - bias, total: total)
    }

    /// The raw projection on the vertical, offset included, °/s.
    func rawVertical(_ value: XRCMotionVector) -> Double {
        value.x * up.x + value.y * up.y + value.z * up.z
    }
}
