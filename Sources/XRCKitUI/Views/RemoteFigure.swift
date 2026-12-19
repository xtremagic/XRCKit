#if os(iOS)
import simd
import SwiftUI

/// The remote in 3D, turned like the real one: see ``RemoteFigureRenderer``.
///
/// Readings arrive about 20 times per second: the figure moves smoothly between them by interpolating its
/// quaternion, except with Reduce Motion.
struct RemoteFigure: View {
    let attitude: RemoteAttitude
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RemoteFigureCanvas(quaternion: attitude.quaternion)
            .animation(reduceMotion ? nil : .linear(duration: 0.06), value: attitude.quaternion)
    }
}

/// The drawing, animatable through its quaternion's four components.
private struct RemoteFigureCanvas: View, Animatable {
    var quaternion: SIMD4<Double>
    @Environment(\.colorScheme) private var colorScheme

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(quaternion.x, quaternion.y), AnimatablePair(quaternion.z, quaternion.w)) }
        set { quaternion = SIMD4(newValue.first.first, newValue.first.second, newValue.second.first, newValue.second.second) }
    }

    var body: some View {
        // Interpolated components aren't a unit quaternion: normalized here.
        let length = simd_length(quaternion)
        let rotation = length > 1e-9 ? simd_quatd(vector: quaternion / length) : simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        let renderer = RemoteFigureRenderer(rotation: rotation, isDark: colorScheme == .dark)
        Canvas { context, size in
            renderer.draw(in: &context, size: size)
        }
    }
}
#endif
