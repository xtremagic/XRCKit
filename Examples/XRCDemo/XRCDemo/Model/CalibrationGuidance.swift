#if DEBUG
import Foundation
import XRCKit

/// How a calibration campaign shows the remote's angle.
enum CalibrationMode: String, Codable, Sendable, CaseIterable, Identifiable {
    /// The live dial shows the current angle and the target: for calibrating the recognition of gestures.
    /// The angles reached come from the gyroscope itself, so they say nothing about its accuracy.
    case guided
    /// The target only; the measured angle is shown after the gesture. The turn is made against an
    /// independent physical reference (the printed protractor), the only way to check the gyroscope's angles.
    case validation

    var id: Self { self }

    var title: String {
        switch self {
        case .guided: "Guided"
        case .validation: "Independent Validation"
        }
    }
}

struct CalibrationGuidanceSettings: Codable, Equatable, Sendable {
    /// The target is reached within this many degrees either side.
    var tolerance: Double = 5
    /// Turned this many degrees the wrong way: the dial turns red.
    var wrongWay: Double = 5
    /// After the target sound, the remote must leave the target zone by this many more degrees before the
    /// sound can play again: one sound per approach.
    var rearm: Double = 3
    /// Still: each gyroscope axis varies less than this standard deviation, °/s, whatever its offset.
    var stillDeviation: Double = 1.5
    /// Seconds still before the position becomes 0°.
    var stillDuration: Double = 1

    static let toleranceRange: ClosedRange<Double> = 1...15
}

/// What the dial did during a measurement, saved with it. The dial uses its own orientation tracker, zeroed
/// before each measurement with the gyroscope offset measured while the remote was still; the recorded raw
/// readings and the computed data don't depend on it.
struct CalibrationGuidance: Codable, Equatable, Sendable {
    struct DialPoint: Codable, Equatable, Sendable {
        /// Seconds from the start of the recording.
        var t: Double
        /// Degrees from the 0° set before the measurement, positive clockwise.
        var angle: Double
    }

    var mode: CalibrationMode
    var settings: CalibrationGuidanceSettings
    /// Gyroscope offset around the vertical measured while still, before 0° was set, °/s, positive
    /// counterclockwise (the raw projection's sign); removed from the dial's readings.
    var offset: Double
    /// Seconds between setting 0° and the start of the recording.
    var zeroedBefore: Double
    /// The dial's angle after each gyroscope reading of the recording.
    var dial: [DialPoint]
    /// Times the target zone was entered with the sound played, seconds from the start of the recording.
    var reached: [Double]
    /// The dial's angle at the stop signal.
    var angleAtStop: Double?
    /// Gaps in the readings the dial couldn't integrate since 0° was set.
    var interruptions: Int
    /// Whether the current angle was visible during the gesture.
    var angleShown: Bool
}

/// Detects a remote lying still from the spread of its gyroscope readings, not their size: a remote whose
/// gyroscope reads several °/s at rest is still recognized as still. Gives the mean offset around the vertical
/// over the still period.
struct StillnessDetector {
    var settings: CalibrationGuidanceSettings

    private var window: [(time: Double, value: XRCMotionVector, vertical: Double)] = []

    init(settings: CalibrationGuidanceSettings = CalibrationGuidanceSettings()) {
        self.settings = settings
    }

    /// Takes a gyroscope reading and its raw projection on the vertical, both °/s.
    mutating func add(_ value: XRCMotionVector, vertical: Double, at time: Double) {
        window.append((time, value, vertical))
        window.removeAll { $0.time < time - settings.stillDuration - 0.5 }
    }

    mutating func clear() {
        window = []
    }

    /// Still for the last ``CalibrationGuidanceSettings/stillDuration`` seconds up to `time`.
    func isStill(at time: Double) -> Bool {
        let recent = recent(at: time)
        guard recent.count >= 5, let first = recent.first, time - first.time >= settings.stillDuration,
              time - (recent.last?.time ?? 0) < 0.5 else { return false }
        let axes: [KeyPath<XRCMotionVector, Double>] = [\.x, \.y, \.z]
        return axes.allSatisfy { axis in Self.deviation(recent.map { $0.value[keyPath: axis] }) <= settings.stillDeviation }
    }

    /// Mean raw vertical speed over the still period up to `time`, °/s: the gyroscope's offset there.
    func meanVertical(at time: Double) -> Double? {
        let recent = recent(at: time)
        guard !recent.isEmpty else { return nil }
        return recent.map(\.vertical).reduce(0, +) / Double(recent.count)
    }

    private func recent(at time: Double) -> [(time: Double, value: XRCMotionVector, vertical: Double)] {
        window.filter { $0.time >= time - settings.stillDuration - 0.15 && $0.time <= time }
    }

    static func deviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
    }
}

/// Where the remote is relative to its target, and when the target sound plays.
struct TargetGuide: Equatable {
    enum Zone: Equatable {
        /// Turning toward the target, or not yet.
        case toward
        /// Within the tolerance.
        case reached
        /// Past the target.
        case over
        /// The wrong way.
        case wrongWay
    }

    /// Requested angle, positive clockwise.
    var target: Double
    var settings: CalibrationGuidanceSettings
    private(set) var armed = true

    init(target: Double, settings: CalibrationGuidanceSettings) {
        self.target = target
        self.settings = settings
    }

    /// Degrees turned in the requested direction.
    func progress(_ angle: Double) -> Double {
        target >= 0 ? angle : -angle
    }

    func zone(_ angle: Double) -> Zone {
        let progress = progress(angle)
        let goal = abs(target)
        if progress < -settings.wrongWay { return .wrongWay }
        if abs(progress - goal) <= settings.tolerance { return .reached }
        return progress > goal ? .over : .toward
    }

    /// Takes the current angle; returns true when the target sound should play: entering the target zone
    /// once per approach.
    mutating func update(_ angle: Double) -> Bool {
        let distance = abs(progress(angle) - abs(target))
        if distance <= settings.tolerance {
            guard armed else { return false }
            armed = false
            return true
        }
        if distance > settings.tolerance + settings.rearm { armed = true }
        return false
    }
}
#endif
