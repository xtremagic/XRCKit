#if DEBUG
import XRCKit

/// EXPERIMENTAL. The remote's rotation speed around the vertical: the gyroscope's reading projected on the
/// up direction given by the accelerometer, with the gyroscope's offset at rest removed. Used by
/// ``RotationGestureDetector`` and ``RelativeOrientationTracker``, each with its own instance.
struct VerticalRateEstimator {
    struct Reading: Equatable {
        /// Speed around the vertical, offset removed, °/s, positive counterclockwise seen from above.
        var vertical: Double
        /// The reading's magnitude on all three axes, offset included, °/s.
        var total: Double
    }

    /// Below this total speed, in °/s, the remote may be still.
    static let stillRate: Double = 8
    /// Seconds below ``stillRate`` before the offset is learned.
    static let stillTime: Double = 0.5

    /// The direction away from the ground, in the remote's axes; screen up until a reading tells otherwise.
    private(set) var up = XRCMotionVector(x: 0, y: 0, z: 1)
    private(set) var hasGravity = false
    /// The gyroscope's offset around the vertical, learned while the remote is still, °/s. The chip's
    /// zero-rate level is a few °/s.
    private(set) var bias: Double = 0

    private var stillSince: Double?

    /// Takes an accelerometer reading, in g, in the remote's axes.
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

    /// Sets the offset around the vertical, °/s, measured elsewhere (a remote whose gyroscope reads above
    /// ``stillRate`` at rest never learns it here). Learning, when it happens, goes on from this value.
    mutating func setBias(_ value: Double) {
        bias = value
    }

    /// Takes a gyroscope reading, in °/s, in the remote's axes. The offset is learned only when
    /// `learnsBias` is true and the remote has stayed below ``stillRate`` for ``stillTime``.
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
}
#endif
