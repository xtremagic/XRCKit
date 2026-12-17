#if DEBUG
import XRCKit

/// EXPERIMENTAL. The remote's orientation around the vertical, relative to a reference set by ``reset()``:
/// the gyroscope's vertical speed integrated continuously. Independent of ``RotationGestureDetector``: it
/// follows every movement, small turns, turns during the detector's pause after an event, and slow ones.
///
/// An estimate, never a heading: the remote has no compass, so the angle drifts with the gyroscope's
/// residual offset and is lost when readings stop. Drift at rest is limited two ways: the offset is learned
/// while the remote is still, and readings at rest (the remote still, the vertical speed below
/// ``Settings/restRate``) add nothing.
///
/// Pure and driven by the readings' times, like the detector: the same readings always give the same angle.
struct RelativeOrientationTracker {
    struct Settings: Codable, Equatable, Sendable {
        /// With the remote still, a vertical speed below this, in °/s, is taken as rest and adds nothing:
        /// turns slower than this aren't followed.
        var restRate: Double = 3
        /// A gap between readings longer than this, in seconds, isn't integrated: the angle turned in it is
        /// unknown.
        var maximumGap: Double = 0.3
    }

    var settings = Settings()

    /// Degrees turned since the reference, positive clockwise seen from above, not wrapped: +450 is one
    /// turn and a quarter clockwise.
    private(set) var angle: Double = 0
    /// The latest vertical speed, offset removed, °/s, positive clockwise seen from above.
    private(set) var rate: Double = 0
    /// Whether the latest reading was taken as rest.
    private(set) var isAtRest = true
    /// Gaps not integrated since the reference: the angle may be off by what was turned during them.
    private(set) var interruptions = 0

    private var rates = VerticalRateEstimator()
    private var previous: (time: Double, rate: Double)?

    init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// The orientation relative to the reference, wrapped to −180…180°, positive clockwise.
    var orientation: Double { Self.wrapped(angle) }
    var up: XRCMotionVector { rates.up }
    var hasGravity: Bool { rates.hasGravity }
    /// The gyroscope's offset around the vertical, learned at rest, °/s.
    var bias: Double { rates.bias }

    /// Takes an accelerometer reading, in g, in the remote's axes.
    mutating func acceleration(_ value: XRCMotionVector) {
        rates.acceleration(value)
    }

    /// Takes a gyroscope reading, in °/s, in the remote's axes.
    mutating func rotationRate(_ value: XRCMotionVector, at time: Double) {
        let reading = rates.rotationRate(value, at: time, learnsBias: true)
        let clockwise = -reading.vertical
        let rest = reading.total < VerticalRateEstimator.stillRate && abs(clockwise) < settings.restRate
        let counted = rest ? 0 : clockwise
        if let previous {
            let gap = time - previous.time
            if gap > settings.maximumGap {
                interruptions += 1
            } else if gap > 0 {
                angle += (previous.rate + counted) / 2 * gap
            }
        }
        previous = (time, counted)
        rate = clockwise
        isAtRest = rest
    }

    /// Uses a gyroscope offset around the vertical measured elsewhere, °/s, raw projection's sign
    /// (positive counterclockwise).
    mutating func setOffset(_ bias: Double) {
        rates.setBias(bias)
    }

    /// Makes the current orientation the reference, 0°. Keeps the learned offset.
    mutating func reset() {
        angle = 0
        interruptions = 0
    }

    /// An angle in degrees wrapped to −180…180: 359 is −1, 540 is 180.
    static func wrapped(_ degrees: Double) -> Double {
        var result = degrees.truncatingRemainder(dividingBy: 360)
        if result > 180 { result -= 360 } else if result <= -180 { result += 360 }
        return result
    }

    /// Replays recorded readings, in time order: the angle after each gyroscope reading.
    static func replay(_ samples: [MotionRecording.Sample], settings: Settings = Settings())
        -> [(time: Double, angle: Double)] {
        var tracker = RelativeOrientationTracker(settings: settings)
        var angles: [(time: Double, angle: Double)] = []
        for sample in samples.sorted(by: { $0.time < $1.time }) {
            switch sample.sensor {
            case .accelerometer: tracker.acceleration(sample.value)
            case .gyroscope:
                tracker.rotationRate(sample.value, at: sample.time)
                angles.append((sample.time, tracker.angle))
            }
        }
        return angles
    }
}
#endif
