#if DEBUG
import Foundation
import XRCKit

/// EXPERIMENTAL. Recognizes a turn of the remote around the vertical (flat on a table, or held level) from
/// its gyroscope: its direction, its start and end, the angle turned, quarter and half turns. One event per
/// gesture. The instrumented twin of XRCKit's `XRCTurnDetector`: same algorithm, plus the starts and
/// rejections the calibration tools need. Its defaults are the thresholds used before calibration; XRCKit's
/// presets come from Guided Calibration (see ``MotionRecording``).
///
/// Pure and driven by the readings' times: the same readings always give the same events, live or
/// replayed from a recording.
struct RotationGestureDetector {
    struct Settings: Codable, Equatable, Sendable {
        /// A gesture starts when the vertical rotation speed exceeds this, in °/s.
        var startRate: Double = 60
        /// It ends when the speed stays below this for ``endHold``, in °/s.
        var endRate: Double = 25
        /// Seconds below ``endRate`` that end a gesture.
        var endHold: Double = 0.08
        /// Smallest angle that makes an event, in degrees.
        var minimumAngle: Double = 45
        /// The gesture's peak speed must reach this, in °/s.
        var minimumPeakRate: Double = 90
        /// Shortest and longest gesture, in seconds.
        var minimumDuration: Double = 0.1
        var maximumDuration: Double = 2
        /// Share of the rotation that must be around the vertical, from 0 to 1: rejects tilts and wrist rolls.
        var minimumFlatness: Double = 0.6
        /// Seconds after an event during which no gesture starts: the hand's return doesn't count.
        var refractory: Double = 0.4
        /// A gap between readings longer than this, in seconds, interrupts a gesture: the angle would be a
        /// guess.
        var maximumGap: Double = 0.3
    }

    enum Direction: String, Codable, Sendable {
        case clockwise, counterclockwise

        /// Seen from above: a positive speed around "up" is counterclockwise.
        init(rate: Double) { self = rate < 0 ? .clockwise : .counterclockwise }
    }

    enum Size: String, Sendable {
        case quarter, half, other

        init(angle: Double) {
            switch angle {
            case 60..<135: self = .quarter
            case 135..<270: self = .half
            default: self = .other
            }
        }
    }

    /// A recognized gesture.
    struct Event: Equatable, Sendable {
        var direction: Direction
        /// Degrees turned, positive.
        var angle: Double
        var size: Size { Size(angle: angle) }
        var start: Double
        var end: Double
        /// Highest vertical speed, °/s, positive.
        var peakRate: Double
        /// Share of the rotation around the vertical.
        var flatness: Double
        var duration: Double { end - start }
    }

    /// A gesture that started but made no event, and why: what the tuning needs to see.
    struct Rejection: Equatable, Sendable {
        enum Reason: String, Sendable {
            case tooSmall = "angle too small"
            case tooSlow = "peak speed too low"
            case tooShort = "too short"
            case tooLong = "too long"
            case notFlat = "not flat: a tilt or a roll"
            case interrupted = "readings interrupted"
        }
        var reason: Reason
        var direction: Direction
        var angle: Double
        var start: Double
        var end: Double
    }

    enum Output: Equatable, Sendable {
        case began(Direction, at: Double)
        case recognized(Event)
        case rejected(Rejection)
    }

    /// The gesture under way.
    struct Gesture: Equatable {
        var direction: Direction
        var start: Double
        /// Signed angle, degrees, positive counterclockwise.
        var angle: Double
        var peakRate: Double
        var vertical: Double
        var total: Double
        var quietSince: Double?
        var flatness: Double { total > 0 ? vertical / total : 0 }
    }

    var settings = Settings()

    /// The direction away from the ground, in the remote's axes, from the accelerometer; screen up until a
    /// reading tells otherwise.
    var up: XRCMotionVector { rates.up }
    var hasGravity: Bool { rates.hasGravity }
    /// The gyroscope's offset around the vertical, learned while the remote is still and no gesture is under
    /// way, °/s.
    var bias: Double { rates.bias }
    private(set) var gesture: Gesture?
    /// The latest vertical speed, bias removed, °/s, positive counterclockwise.
    private(set) var verticalRate: Double = 0

    private var rates = VerticalRateEstimator()
    private var previous: (time: Double, vertical: Double, total: Double)?
    private var refractoryUntil: Double = -.infinity

    init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// Takes an accelerometer reading, in g, in the remote's axes.
    mutating func acceleration(_ value: XRCMotionVector, at time: Double) {
        rates.acceleration(value)
    }

    /// Takes a gyroscope reading, in °/s, in the remote's axes. Returns what changed.
    mutating func rotationRate(_ value: XRCMotionVector, at time: Double) -> [Output] {
        let reading = rates.rotationRate(value, at: time, learnsBias: gesture == nil)
        let vertical = reading.vertical
        let total = reading.total
        verticalRate = vertical
        defer { previous = (time, vertical, total) }

        var outputs: [Output] = []
        if var current = gesture, let previous {
            let gap = time - previous.time
            if gap > settings.maximumGap {
                outputs.append(.rejected(rejection(current, .interrupted, end: previous.time)))
                gesture = nil
                return outputs
            }
            current.angle += (previous.vertical + vertical) / 2 * gap
            current.vertical += (abs(previous.vertical) + abs(vertical)) / 2 * gap
            current.total += (previous.total + total) / 2 * gap
            let reversed = Direction(rate: vertical) != current.direction && abs(vertical) >= settings.endRate
            if abs(vertical) < settings.endRate || reversed {
                if current.quietSince == nil { current.quietSince = previous.time }
            } else {
                current.quietSince = nil
                current.peakRate = max(current.peakRate, abs(vertical))
            }
            gesture = current
            if reversed || (current.quietSince.map { time - $0 >= settings.endHold } ?? false)
                || time - current.start > settings.maximumDuration {
                outputs.append(finish(current, at: current.quietSince ?? time))
                gesture = nil
            }
            return outputs
        }

        guard abs(vertical) >= settings.startRate, time >= refractoryUntil else { return outputs }
        // The turn began at the previous reading, still below the threshold: count from there.
        let start = previous.map { time - $0.time <= settings.maximumGap ? $0.time : time } ?? time
        var new = Gesture(direction: Direction(rate: vertical), start: start, angle: 0, peakRate: abs(vertical),
                          vertical: 0, total: 0)
        if let previous, previous.time == start {
            let gap = time - start
            new.angle = (previous.vertical + vertical) / 2 * gap
            new.vertical = (abs(previous.vertical) + abs(vertical)) / 2 * gap
            new.total = (previous.total + total) / 2 * gap
        }
        gesture = new
        outputs.append(.began(new.direction, at: start))
        return outputs
    }

    private mutating func finish(_ gesture: Gesture, at end: Double) -> Output {
        let angle = abs(gesture.angle)
        let reason: Rejection.Reason? =
            if end - gesture.start > settings.maximumDuration { .tooLong }
            else if end - gesture.start < settings.minimumDuration { .tooShort }
            else if gesture.flatness < settings.minimumFlatness { .notFlat }
            else if gesture.peakRate < settings.minimumPeakRate { .tooSlow }
            else if angle < settings.minimumAngle { .tooSmall }
            else { nil }
        if let reason { return .rejected(rejection(gesture, reason, end: end)) }
        refractoryUntil = end + settings.refractory
        return .recognized(Event(direction: gesture.direction, angle: angle, start: gesture.start, end: end,
                                 peakRate: gesture.peakRate, flatness: gesture.flatness))
    }

    private func rejection(_ gesture: Gesture, _ reason: Rejection.Reason, end: Double) -> Rejection {
        Rejection(reason: reason, direction: gesture.direction, angle: abs(gesture.angle), start: gesture.start,
                  end: end)
    }
}

extension RotationGestureDetector {
    /// Replays recorded readings, in time order, and returns what the detector reported.
    static func replay(_ samples: [MotionRecording.Sample], settings: Settings) -> [Output] {
        var detector = RotationGestureDetector(settings: settings)
        var outputs: [Output] = []
        for sample in samples.sorted(by: { $0.time < $1.time }) {
            switch sample.sensor {
            case .accelerometer: detector.acceleration(sample.value, at: sample.time)
            case .gyroscope: outputs += detector.rotationRate(sample.value, at: sample.time)
            }
        }
        return outputs
    }
}

extension RotationGestureDetector {
    /// The vertical rotation speed after each gyroscope reading of a recording, bias removed, °/s,
    /// positive counterclockwise seen from above.
    static func verticalRates(_ samples: [MotionRecording.Sample], settings: Settings) -> [(time: Double, rate: Double)] {
        var detector = RotationGestureDetector(settings: settings)
        var rates: [(time: Double, rate: Double)] = []
        for sample in samples.sorted(by: { $0.time < $1.time }) {
            switch sample.sensor {
            case .accelerometer: detector.acceleration(sample.value, at: sample.time)
            case .gyroscope:
                _ = detector.rotationRate(sample.value, at: sample.time)
                rates.append((sample.time, detector.verticalRate))
            }
        }
        return rates
    }
}

extension RotationGestureDetector.Direction {
    var title: String { self == .clockwise ? "Clockwise" : "Counterclockwise" }
    var symbol: String { self == .clockwise ? "arrow.clockwise" : "arrow.counterclockwise" }
}

extension RotationGestureDetector.Size {
    var title: String {
        switch self {
        case .quarter: "Quarter turn"
        case .half: "Half turn"
        case .other: "Turn"
        }
    }
}

extension RotationGestureDetector.Event {
    var summary: String {
        "\(size.title) \(direction.title.lowercased()): \(Int(angle.rounded()))° in \(Int((duration * 1000).rounded())) ms, peak \(Int(peakRate.rounded())) °/s"
    }
}
#endif
