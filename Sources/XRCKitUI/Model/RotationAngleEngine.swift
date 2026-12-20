#if os(iOS)
import Foundation
import simd
import XRCKit

/// Rotation Lab's angle around the vertical: how far the remote has turned since a reference, from its
/// accelerometer and gyroscope readings. The dial shows it; turn recognition is XRCKit's ``XRCTurnDetector``.
///
/// Built on the Motion figure's ``RemoteAttitudeEstimator``: the same tilt, the same gyroscope offset measured
/// at rest, the same heading. Nothing is integrated before the offset is measured (``isCalibrated``), nor while
/// the remote is at rest. Clockwise is positive here, seen from above.
struct RotationAngleEngine {
    private var estimator = RemoteAttitudeEstimator()
    private var latestRate: SIMD3<Double>?

    /// Degrees turned clockwise since the reference, not wrapped.
    var angle: Double { -estimator.turned }
    /// The rotation speed around the vertical, offset removed, °/s, clockwise positive; 0 without gravity or
    /// gyroscope readings.
    var rate: Double {
        guard let latestRate, let attitude = estimator.attitude else { return 0 }
        let up = attitude.up
        return -simd_dot(latestRate - estimator.offset, up)
    }
    var isStill: Bool { estimator.isStill }
    /// Whether the gyroscope's offset was measured since the readings (re)started.
    var isCalibrated: Bool { estimator.isCalibrated }
    /// Whether gravity is known: the angle exists.
    var hasGravity: Bool { estimator.attitude != nil }
    /// Times the reference started again after a long interruption (a disconnection): the angle went back to 0.
    var restarts: Int { estimator.restarts }

    mutating func acceleration(_ sample: XRCMotionSample) {
        estimator.acceleration(sample)
    }

    mutating func rotationRate(_ sample: XRCMotionSample) {
        estimator.rotationRate(sample)
        latestRate = SIMD3(sample.value)
    }

    /// Makes the current heading the reference, 0°. Keeps the tilt and the offset.
    mutating func reset() {
        estimator.resetHeading()
    }
}
#endif
