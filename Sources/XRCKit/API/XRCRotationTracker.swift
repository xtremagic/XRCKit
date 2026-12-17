import Foundation

/// Follows how far the remote has turned around the vertical since a reference you set, from its accelerometer
/// and gyroscope readings.
///
/// **Experimental.** See <doc:DetectingTurns>. The remote has no compass: this is an angle relative to the
/// moment of ``reset()``, never a heading, and it drifts slowly. Each time the remote stays still for a
/// second, the tracker measures the gyroscope's offset around the vertical and removes it from then on; with
/// the offset measured, calibration on a real remote measured a drift of a few degrees per minute at rest,
/// against about 3° per second without it.
///
/// ```swift
/// var tracker = XRCRotationTracker()
/// tracker.acceleration(sample)    // accelerometer readings
/// tracker.rotationRate(sample)    // gyroscope readings
/// if tracker.isCalibrated { tracker.reset() }   // the remote's position is now 0°
/// print(tracker.angle)            // degrees since then, positive clockwise
/// ```
///
/// Feed it every reading of both sensors in the order they arrive. Pure and driven by the readings' times.
public struct XRCRotationTracker: Sendable {
    /// Degrees turned since ``reset()``, positive clockwise seen from above, not wrapped: 450 is one turn and
    /// a quarter clockwise.
    public private(set) var angle: Double = 0
    /// The latest rotation speed around the vertical, offset removed, degrees per second, positive clockwise.
    public private(set) var rate: Double = 0
    /// Whether the remote has been still (each gyroscope axis steady) for the last second.
    public private(set) var isStill = false
    /// Whether the gyroscope's offset has been measured: until then, the angle drifts quickly.
    public private(set) var isCalibrated = false
    /// Gaps in the readings longer than 0.3 s since ``reset()``: the angle turned during them is unknown.
    public private(set) var interruptions = 0

    /// Still: each gyroscope axis varies less than this standard deviation, °/s, whatever its offset.
    static let stillDeviation: Double = 1.5
    /// Seconds still before the offset is measured.
    static let stillDuration: Double = 1
    /// With the remote at rest, a speed below this, °/s, adds nothing.
    static let restRate: Double = 3
    static let maximumGap: Double = 0.3

    private var rates = VerticalRate()
    private var origin: ContinuousClock.Instant?
    private var previous: (time: Double, rate: Double)?
    private var window: [(time: Double, value: XRCMotionVector, vertical: Double)] = []

    public init() {}

    /// The angle since ``reset()`` wrapped to −180…180°, positive clockwise.
    public var orientation: Double {
        var result = angle.truncatingRemainder(dividingBy: 360)
        if result > 180 { result -= 360 } else if result <= -180 { result += 360 }
        return result
    }

    /// Takes an accelerometer reading: it tells where the ground is.
    public mutating func acceleration(_ sample: XRCMotionSample) {
        rates.acceleration(sample.value)
    }

    /// Takes a gyroscope reading.
    public mutating func rotationRate(_ sample: XRCMotionSample) {
        let origin = self.origin ?? sample.receivedAt
        self.origin = origin
        let time = XRCTurnDetector.seconds(origin.duration(to: sample.receivedAt))
        measureOffset(sample.value, at: time)
        let reading = rates.rotationRate(sample.value, at: time, learnsBias: !isCalibrated)
        let clockwise = -reading.vertical
        let rest = reading.total < VerticalRate.stillRate && abs(clockwise) < Self.restRate
        let counted = rest ? 0 : clockwise
        if let previous {
            let gap = time - previous.time
            if gap > Self.maximumGap {
                interruptions += 1
            } else if gap > 0 {
                angle += (previous.rate + counted) / 2 * gap
            }
        }
        previous = (time, counted)
        rate = clockwise
    }

    /// Makes the remote's current position the reference, 0°. Keeps the measured offset.
    public mutating func reset() {
        angle = 0
        interruptions = 0
    }

    private mutating func measureOffset(_ value: XRCMotionVector, at time: Double) {
        window.append((time, value, rates.rawVertical(value)))
        window.removeAll { $0.time < time - Self.stillDuration - 0.15 }
        guard window.count >= 5, let first = window.first, time - first.time >= Self.stillDuration * 0.9 else {
            isStill = false
            return
        }
        let axes: [KeyPath<XRCMotionVector, Double>] = [\.x, \.y, \.z]
        isStill = axes.allSatisfy { axis in Self.deviation(window.map { $0.value[keyPath: axis] }) <= Self.stillDeviation }
        if isStill {
            rates.setBias(window.map(\.vertical).reduce(0, +) / Double(window.count))
            isCalibrated = true
        }
    }

    static func deviation(_ values: [Double]) -> Double {
        guard values.count > 1 else { return 0 }
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
    }
}
