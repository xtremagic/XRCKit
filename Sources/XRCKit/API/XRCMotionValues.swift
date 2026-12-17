import Foundation

/// Three values along the remote's axes.
///
/// In ``XRCMotionSample/value`` and ``XRCOrientation/up``, the axes are the remote's own, like an iPhone's:
/// with the remote's face (the side with its screen) toward you and its top up, x points to its right side,
/// y to its top, and z out of its face. See <doc:UsingMotion> for how they were determined.
public struct XRCMotionVector: Hashable, Sendable, CustomStringConvertible {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    /// The vector of length zero.
    public static let zero = XRCMotionVector(x: 0, y: 0, z: 0)

    /// The length of the vector.
    public var magnitude: Double { (x * x + y * y + z * z).squareRoot() }

    public var description: String {
        String(format: "(%+.3f, %+.3f, %+.3f)", x, y, z)
    }

    func dot(_ other: XRCMotionVector) -> Double { x * other.x + y * other.y + z * other.z }

    static func + (lhs: XRCMotionVector, rhs: XRCMotionVector) -> XRCMotionVector {
        XRCMotionVector(x: lhs.x + rhs.x, y: lhs.y + rhs.y, z: lhs.z + rhs.z)
    }

    static func - (lhs: XRCMotionVector, rhs: XRCMotionVector) -> XRCMotionVector {
        XRCMotionVector(x: lhs.x - rhs.x, y: lhs.y - rhs.y, z: lhs.z - rhs.z)
    }

    static func * (lhs: XRCMotionVector, rhs: Double) -> XRCMotionVector {
        XRCMotionVector(x: lhs.x * rhs, y: lhs.y * rhs, z: lhs.z * rhs)
    }
}

/// One reading of the remote's accelerometer or gyroscope, as the remote measured it.
///
/// Accelerometer readings are in g (1 g = 9.80665 m/s²) and include gravity: a remote at rest measures
/// about 1 g pointing up, away from the ground. Gyroscope readings are in degrees per second, positive for
/// a counterclockwise rotation seen from the positive end of the axis. XRCKit applies no filter and no
/// calibration to them.
public struct XRCMotionSample: Hashable, Sendable {
    /// The reading in the remote's axes (see ``XRCMotionVector``).
    public let value: XRCMotionVector
    /// The reading as the remote sent it, in its sensor chip's axes. Useful for diagnostics only: the
    /// chip's mounting may differ between hardware revisions.
    public let sensorValue: XRCMotionVector
    /// When the reading reached the device. The remote doesn't timestamp its readings: Bluetooth adds a
    /// variable delay, so intervals between readings are approximate.
    public let receivedAt: ContinuousClock.Instant

    /// Creates a reading, for previews and tests. The sensor value is derived from `value`.
    public init(value: XRCMotionVector, receivedAt: ContinuousClock.Instant) {
        self.init(value: value, sensorValue: MotionAxes.sensorAxes(from: value), receivedAt: receivedAt)
    }

    init(value: XRCMotionVector, sensorValue: XRCMotionVector, receivedAt: ContinuousClock.Instant) {
        self.value = value
        self.sensorValue = sensorValue
        self.receivedAt = receivedAt
    }
}

/// The remote's tilt relative to the ground, computed by XRCKit from its accelerometer.
///
/// At rest, the accelerometer measures only gravity, which tells which way is up. That gives the
/// remote's tilt, never its heading: turning the remote on a table changes nothing. Angles are reliable
/// only while the remote is still; moving it adds the hand's acceleration.
public struct XRCOrientation: Hashable, Sendable {
    /// Which way the remote is turned, within the angles of ``XRCOrientationSettings``.
    @nonexhaustive
    public enum Position: Hashable, Sendable, CustomStringConvertible {
        /// Lying with its face up: its screen toward the ceiling.
        case faceUp
        /// Lying with its face down: its screen against the table.
        case faceDown
        /// Standing on its bottom end, top up.
        case upright
        /// Standing on its top end, top down.
        case upsideDown
        /// On its side, its left side up (rolled to the right, seen from its bottom end).
        case leftSideUp
        /// On its side, its right side up (rolled to the left, seen from its bottom end).
        case rightSideUp
        /// Between positions, shaken, falling, or not stable long enough yet.
        case undetermined

        public var description: String {
            switch self {
            case .faceUp: "face up"
            case .faceDown: "face down"
            case .upright: "upright"
            case .upsideDown: "upside down"
            case .leftSideUp: "left side up"
            case .rightSideUp: "right side up"
            case .undetermined: "undetermined"
            }
        }
    }

    /// The position, once it has been held for ``XRCOrientationSettings/minimumDuration``.
    public let position: Position
    /// Elevation of the remote's top, in degrees: 0 when lying flat, +90 upright, −90 upside down.
    public let pitch: Double
    /// Rotation around the remote's top axis, in degrees: 0 face up, +90 left side up, −90 right side up,
    /// ±180 face down. `nil` when the remote is nearly upright or upside down, where it isn't defined.
    public let roll: Double?
    /// True when the accelerometer readings have been steady and close to 1 g for
    /// ``XRCOrientationSettings/stillDuration``. A rotation around the vertical axis doesn't change the
    /// readings, so it isn't seen as motion.
    public let isStill: Bool
    /// The direction away from the ground, in the remote's axes: a vector of length 1, smoothed.
    public let up: XRCMotionVector
    /// When the reading behind this orientation reached the device.
    public let measuredAt: ContinuousClock.Instant

    /// Creates an orientation, for previews and tests.
    public init(position: Position, pitch: Double, roll: Double?, isStill: Bool, up: XRCMotionVector,
                measuredAt: ContinuousClock.Instant) {
        self.position = position
        self.pitch = pitch
        self.roll = roll
        self.isStill = isStill
        self.up = up
        self.measuredAt = measuredAt
    }
}

/// How XRCKit turns accelerometer readings into an ``XRCOrientation``.
///
/// The defaults come from the first XRC prototypes; they aren't calibrated for the
/// final hardware and may change. Adjust them to your routine: a longer ``minimumDuration`` ignores brief
/// tilts, a shorter one reacts sooner.
public struct XRCOrientationSettings: Hashable, Sendable {
    /// A position is entered when the remote is within this angle of it, in degrees. Default 30.
    public var enterAngle: Double = 30
    /// A position is kept until the remote is beyond this angle of it, in degrees, so that it doesn't
    /// flicker at a boundary. At least ``enterAngle``. Default 40.
    public var exitAngle: Double = 40
    /// How long a new position must hold before ``XRCOrientation/position`` changes. Zero changes it at
    /// the first reading. Default 200 ms (about four readings).
    public var minimumDuration: Duration = .milliseconds(200)
    /// Weight of each new reading in the smoothed direction, from 0 (exclusive) to 1 (no smoothing).
    /// Default 0.5.
    public var smoothing: Double = 0.5
    /// A reading whose magnitude differs from 1 g by more than this, in g, is taken as motion: the position
    /// becomes undetermined. Default 0.4.
    public var accelerationTolerance: Double = 0.4
    /// The remote is still when its readings stay within ``stillTolerance`` of each other, and within
    /// 0.1 g of 1 g, for this long. Default 300 ms.
    public var stillDuration: Duration = .milliseconds(300)
    /// The largest change between two readings, in g, while still. Default 0.05.
    public var stillTolerance: Double = 0.05

    public init() {}

    /// The values used: angles ordered, smoothing within (0, 1].
    var normalized: XRCOrientationSettings {
        var settings = self
        settings.enterAngle = min(max(enterAngle, 1), 89)
        settings.exitAngle = min(max(exitAngle, settings.enterAngle), 89)
        settings.minimumDuration = max(minimumDuration, .zero)
        settings.smoothing = smoothing.isFinite ? min(max(smoothing, 0.01), 1) : 1
        settings.accelerationTolerance = max(accelerationTolerance, 0)
        settings.stillDuration = max(stillDuration, .zero)
        settings.stillTolerance = max(stillTolerance, 0)
        return settings
    }
}

/// The remote's axes and its motion chip's.
///
/// The remote's face is the side with its screen. On an XRC with a screen (2026-12-17) the chip reads
/// +1 g on Z with the screen up and +1 g on Y upright, so its Z points out of the screen and its Y to the top;
/// the chip's axes are right-handed (ST's datasheet, "Pin connections"), so its X points to the remote's
/// right. The remote's axes are the chip's. X wasn't measured on that remote.
///
/// History: a measurement on a prototype without a screen (2026-09-29) found Z pointing out of the other
/// side, and XRCKit 0.1 and 0.2 used the chip's axes turned half a turn around Y: face up and face down were
/// swapped on remotes with a screen, and so were the left and right sides.
///
/// The gyroscope is in the same chip and shares its axes (from the datasheet, not measured).
enum MotionAxes {
    static func remoteAxes(from sensor: XRCMotionVector) -> XRCMotionVector {
        sensor
    }

    static func sensorAxes(from remote: XRCMotionVector) -> XRCMotionVector {
        remote
    }
}
