#if os(iOS)
import Foundation
import simd
import XRCKit

/// The remote's attitude as the Motion tab shows it: its tilt from gravity, and how far it has turned around
/// the vertical, from the gyroscope, since a reference.
///
/// The room's axes: x to the viewer's right, y away from the viewer, z up. The remote has no compass, so the
/// turn around z is relative: see ``RemoteAttitudeEstimator`` for the reference.
struct RemoteAttitude: Hashable {
    /// The rotation from the remote's axes to the room's, as a unit quaternion (imaginary x, y, z, real).
    var quaternion: SIMD4<Double>
    /// Degrees turned around the vertical since the reference, positive counterclockwise seen from above.
    /// Not wrapped: two full turns read 720.
    var turned: Double
    /// Whether gyroscope readings arrive: without them, only the tilt is followed.
    var followsTurns: Bool
    /// Whether the gyroscope's offset at rest has been measured since the readings (re)started.
    var isCalibrated: Bool
    /// Whether the remote is at rest: turns aren't integrated, the offset is refined.
    var isStill: Bool

    var rotation: simd_quatd { simd_quatd(vector: quaternion) }

    /// Lying face up, its top pointing away from the viewer.
    static let reference = RemoteAttitude(quaternion: SIMD4(0, 0, 0, 1), turned: 0, followsTurns: false,
                                          isCalibrated: false, isStill: false)

    /// The direction away from the ground, in the remote's axes.
    var up: SIMD3<Double> { rotation.inverse.act(SIMD3(0, 0, 1)) }

    /// The angle between two attitudes' rotations, in degrees.
    func angle(to other: RemoteAttitude) -> Double {
        let dot = min(abs(simd_dot(quaternion, other.quaternion)), 1)
        return 2 * acos(dot) * 180 / .pi
    }
}

extension SIMD3 where Scalar == Double {
    init(_ vector: XRCMotionVector) {
        self.init(vector.x, vector.y, vector.z)
    }
}
#endif
