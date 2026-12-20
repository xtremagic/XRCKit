import Foundation

/// Turns accelerometer readings, in the remote's axes, into an ``XRCOrientation``.
///
/// Pure and driven by the readings' reception times: no timer, so nothing runs between readings.
/// Adapted from an earlier estimator for the remote (same angles, smoothing and position axes), with a minimum
/// duration before a position changes, a magnitude check, and stillness measured in time rather than in
/// readings.
struct OrientationEstimator {
    private(set) var settings: XRCOrientationSettings

    private var smoothed: XRCMotionVector?
    private var up: XRCMotionVector?
    private var previous: (value: XRCMotionVector, time: ContinuousClock.Instant)?
    private var stillSince: ContinuousClock.Instant?
    /// The position with hysteresis, kept through readings that a bump or a fall makes unusable.
    private var held: XRCOrientation.Position = .undetermined
    /// The position with hysteresis, before the minimum duration: undetermined during a bump.
    private var raw: XRCOrientation.Position = .undetermined
    private var candidateSince: ContinuousClock.Instant?
    private var candidate: XRCOrientation.Position = .undetermined
    private(set) var position: XRCOrientation.Position = .undetermined

    init(settings: XRCOrientationSettings) {
        self.settings = settings.normalized
    }

    /// New settings apply from the next reading; the position, its hysteresis and stillness carry on, so
    /// that nothing is reported again only because the settings changed.
    mutating func apply(_ settings: XRCOrientationSettings) {
        self.settings = settings.normalized
    }

    /// Takes one reading, in g. Returns nil until the direction of gravity is known.
    mutating func update(_ sample: XRCMotionVector, at time: ContinuousClock.Instant) -> XRCOrientation? {
        let magnitude = sample.magnitude
        // Steady since the previous reading: the still interval starts there.
        if abs(magnitude - 1) <= 0.1, let previous, (sample - previous.value).magnitude <= settings.stillTolerance {
            if stillSince == nil { stillSince = previous.time }
        } else {
            stillSince = nil
        }
        previous = (sample, time)

        let next = smoothed.map { $0 + (sample - $0) * settings.smoothing } ?? sample
        smoothed = next
        let length = next.magnitude
        if length >= 0.2 { up = next * (1 / length) }

        if length < 0.2 || abs(magnitude - 1) > settings.accelerationTolerance {
            // Shaken or falling: undetermined while it lasts, but the hysteresis keeps the position held
            // before, so that one bump doesn't lose a position kept within the exit angle.
            raw = .undetermined
        } else if let up {
            held = Self.position(for: up, current: held, settings: settings)
            raw = held
        }
        if raw != candidate {
            candidate = raw
            candidateSince = time
        }
        if candidate != position, let since = candidateSince, time - since >= settings.minimumDuration {
            position = candidate
        }

        guard let up else { return nil }
        let pitch = Self.degrees(asin(min(max(up.y, -1), 1)))
        let roll = abs(pitch) > 75 ? nil : Self.degrees(atan2(-up.x, up.z))
        let isStill = stillSince.map { time - $0 >= settings.stillDuration } ?? false
        return XRCOrientation(position: position, pitch: pitch, roll: roll, isStill: isStill, up: up, measuredAt: time)
    }

    /// The current position is kept within the exit angle; otherwise the position within the enter angle,
    /// if any.
    static func position(for up: XRCMotionVector, current: XRCOrientation.Position,
                         settings: XRCOrientationSettings) -> XRCOrientation.Position {
        if let axis = axis(of: current), up.dot(axis) >= cos(radians(settings.exitAngle)) { return current }
        let enter = cos(radians(settings.enterAngle))
        return positions.first { candidate in axis(of: candidate).map { up.dot($0) >= enter } ?? false }
            ?? .undetermined
    }

    static let positions: [XRCOrientation.Position] = [.faceUp, .faceDown, .upright, .upsideDown, .leftSideUp, .rightSideUp]

    /// The direction away from the ground, in the remote's axes, when the remote rests in `position`.
    static func axis(of position: XRCOrientation.Position) -> XRCMotionVector? {
        switch position {
        case .faceUp: XRCMotionVector(x: 0, y: 0, z: 1)
        case .faceDown: XRCMotionVector(x: 0, y: 0, z: -1)
        case .upright: XRCMotionVector(x: 0, y: 1, z: 0)
        case .upsideDown: XRCMotionVector(x: 0, y: -1, z: 0)
        case .leftSideUp: XRCMotionVector(x: -1, y: 0, z: 0)
        case .rightSideUp: XRCMotionVector(x: 1, y: 0, z: 0)
        default: nil
        }
    }

    private static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
    private static func degrees(_ radians: Double) -> Double { radians * 180 / .pi }
}
