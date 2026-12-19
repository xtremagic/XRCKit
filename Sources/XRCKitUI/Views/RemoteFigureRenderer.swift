#if os(iOS)
import simd
import SwiftUI

/// Draws the remote in 3D in a `Canvas`: a rounded slab with its thickness, its button at the center of its
/// face and its screen below the button, seen from the front and above, lit from above.
///
/// An orthographic projection of a small convex mesh: the faces turned toward the viewer never overlap, so
/// they are drawn without sorting. About 40 polygons per frame.
///
/// The camera only looks down (``elevation``), never from the side: at the reference attitude (lying flat,
/// top away from the viewer) the remote's long axis is vertical on screen and its two long edges symmetric.
/// Looking down shows the near edge, so the thickness stays visible; it doesn't turn the figure.
struct RemoteFigureRenderer {
    // The body, in points. Length and width keep the former figure's proportions; the real dimensions
    // aren't documented. The thickness stands for about 5 mm on a body assumed about 85 mm long.
    static let length = 150.0
    static let width = 80.0
    static let cornerRadius = 22.0
    static let thickness = 9.0
    static let cornerSegments = 8
    // On the face, from its center: the button, then the screen below it, and a mark at the top.
    static let buttonCenter = SIMD2(0.0, 2.0)
    static let buttonRadius = 15.0
    static let screenCenter = SIMD2(0.0, -41.0)
    static let screenSize = SIMD2(54.0, 28.0)
    static let topMarkCenter = SIMD2(0.0, 67.0)
    static let topMarkSize = SIMD2(24.0, 4.0)
    /// The viewer looks down at the room from this angle above the horizon, in degrees, straight ahead: a
    /// rotation around the screen's horizontal axis only, which keeps the room's forward direction vertical
    /// on screen.
    static let elevation = 42.0
    /// The dashed circle on the horizontal plane through the remote's center.
    static let groundRadius = 100.0
    /// The height the figure is designed for: larger frames scale it up.
    static let designHeight = 220.0

    let rotation: simd_quatd
    let isDark: Bool

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let scale = min(size.height / Self.designHeight, size.width / Self.designHeight)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let camera = Self.camera
        let transform = Self.transform(rotation)
        func point(_ body: SIMD3<Double>) -> CGPoint {
            let c = transform * body
            return CGPoint(x: center.x + c.x * scale, y: center.y - c.y * scale)
        }
        // A face seen edge-on has no area: rounding mustn't decide whether it is drawn (its outline would
        // show on one side only).
        func facing(_ normal: SIMD3<Double>) -> Double {
            let z = (transform * normal).z
            return abs(z) < Self.edgeOn ? 0 : z
        }

        drawGround(in: &context, camera: camera, center: center, scale: scale)

        let outline = Self.outline
        let half = Self.thickness / 2
        // The edge, segment by segment.
        for i in outline.indices {
            let j = (i + 1) % outline.count
            let normal2 = simd_normalize(outline[i].normal + outline[j].normal)
            let normal = SIMD3(normal2.x, normal2.y, 0)
            let visibility = facing(normal)
            guard visibility > 0 else { continue }
            let a = outline[i].point, b = outline[j].point
            var quad = Path()
            quad.addLines([point(SIMD3(a.x, a.y, half)), point(SIMD3(b.x, b.y, half)),
                           point(SIMD3(b.x, b.y, -half)), point(SIMD3(a.x, a.y, -half))])
            quad.closeSubpath()
            let shade = color(base: isDark ? 0.30 : 0.24, normal: transform * normal)
            context.fill(quad, with: .color(shade))
            // The same color around each piece hides the seams between them. A piece almost edge-on (a
            // slightly tilted table) is a fraction of a point wide: a full stroke would draw it as a line on
            // one side only.
            context.stroke(quad, with: .color(shade), lineWidth: 0.6 * min(visibility / Self.fullSeamFacing, 1))
        }

        let front = SIMD3(0.0, 0.0, 1.0)
        let outlineStroke = Color.white.opacity(isDark ? 0.35 : 0.22)
        if facing(front) > 0 {
            let face = polygon(outline.map(\.point), z: half, point: point)
            context.fill(face, with: .color(color(base: isDark ? 0.17 : 0.12, normal: transform * front)))
            context.stroke(face, with: .color(outlineStroke), lineWidth: 1)
            drawDecals(in: &context, z: half, point: point)
        }
        let back = SIMD3(0.0, 0.0, -1.0)
        if facing(back) > 0 {
            let face = polygon(outline.map(\.point), z: -half, point: point)
            context.fill(face, with: .color(color(base: 0.45, normal: transform * back)))
            context.stroke(face, with: .color(outlineStroke), lineWidth: 1)
            drawBackLabel(in: &context, z: -half, transform: transform, center: center, scale: scale)
        }
    }

    // MARK: Parts

    private func drawGround(in context: inout GraphicsContext, camera: simd_double3x3, center: CGPoint, scale: Double) {
        var ground = Path()
        let steps = 72
        for step in 0...steps {
            let angle = Double(step) / Double(steps) * 2 * .pi
            let c = camera * SIMD3(cos(angle) * Self.groundRadius, sin(angle) * Self.groundRadius, 0)
            let p = CGPoint(x: center.x + c.x * scale, y: center.y - c.y * scale)
            if step == 0 { ground.move(to: p) } else { ground.addLine(to: p) }
        }
        context.stroke(ground, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
    }

    private func drawDecals(in context: inout GraphicsContext, z: Double, point: (SIMD3<Double>) -> CGPoint) {
        let screen = Self.roundedRectangle(center: Self.screenCenter, size: Self.screenSize, radius: 4)
        context.fill(polygon(screen, z: z, point: point), with: .color(.teal.opacity(0.6)))
        let button = Self.circle(center: Self.buttonCenter, radius: Self.buttonRadius)
        let buttonPath = polygon(button, z: z, point: point)
        context.fill(buttonPath, with: .color(.white.opacity(0.85)))
        context.stroke(buttonPath, with: .color(.black.opacity(0.25)), lineWidth: 1)
        let mark = Self.roundedRectangle(center: Self.topMarkCenter, size: Self.topMarkSize, radius: 2)
        context.fill(polygon(mark, z: z, point: point), with: .color(.orange))
    }

    /// "BACK", readable from behind: drawn in the back face's plane, mirrored so that it isn't seen reversed.
    private func drawBackLabel(in context: inout GraphicsContext, z: Double, transform: simd_double3x3,
                               center: CGPoint, scale: Double) {
        let origin = transform * SIMD3(0, 0, z)
        // Seen from behind, the remote's left is the viewer's right; text runs down the remote's top-to-bottom.
        let across = transform * SIMD3(-1, 0, 0)
        let down = transform * SIMD3(0, -1, 0)
        var label = context
        label.transform = CGAffineTransform(a: across.x * scale, b: -across.y * scale,
                                            c: down.x * scale, d: -down.y * scale,
                                            tx: center.x + origin.x * scale, ty: center.y - origin.y * scale)
        label.draw(Text("BACK").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.8)),
                   at: .zero)
    }

    // MARK: Geometry

    /// From the room (x right, y away, z up) to the view (x right, y up, z toward the viewer): a rotation
    /// around x only, so the view's x is the room's x.
    static let camera: simd_double3x3 = {
        let e = elevation * .pi / 180
        return simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, sin(e), cos(e)), SIMD3(0, -cos(e), sin(e))])
    }()

    /// From the remote's axes to the view, for the rotation from the remote's axes to the room's.
    static func transform(_ rotation: simd_quatd) -> simd_double3x3 {
        camera * simd_double3x3(rotation)
    }

    /// Where a point of the remote (its axes, in points from its center) is drawn, relative to the figure's
    /// center, in design points: x to the right, y up, z toward the viewer.
    static func project(_ point: SIMD3<Double>, rotation: simd_quatd) -> SIMD3<Double> {
        transform(rotation) * point
    }

    /// Faces whose normal is this close to the screen's plane are seen edge-on.
    static let edgeOn = 1e-9
    /// Edge pieces facing the viewer at least this much (about 6°) get the full seam stroke.
    static let fullSeamFacing = 0.1

    /// The light's direction in the view: from above, toward the viewer, centered so that the reference
    /// attitude is lit the same on both sides. A turned remote is lit unevenly, like a real one.
    static let light = simd_normalize(SIMD3(0.0, 0.75, 0.55))

    /// The face's outline, counterclockwise seen from the front, with each point's outward direction.
    static let outline: [(point: SIMD2<Double>, normal: SIMD2<Double>)] = {
        let r = cornerRadius
        let corners = [SIMD2(width / 2 - r, length / 2 - r), SIMD2(-width / 2 + r, length / 2 - r),
                       SIMD2(-width / 2 + r, -length / 2 + r), SIMD2(width / 2 - r, -length / 2 + r)]
        var points: [(SIMD2<Double>, SIMD2<Double>)] = []
        for (index, corner) in corners.enumerated() {
            for step in 0...cornerSegments {
                let angle = (Double(index) + Double(step) / Double(cornerSegments)) * .pi / 2
                let normal = SIMD2(cos(angle), sin(angle))
                points.append((corner + normal * r, normal))
            }
        }
        return points
    }()

    static func roundedRectangle(center: SIMD2<Double>, size: SIMD2<Double>, radius: Double) -> [SIMD2<Double>] {
        let corners = [SIMD2(size.x / 2 - radius, size.y / 2 - radius), SIMD2(-size.x / 2 + radius, size.y / 2 - radius),
                       SIMD2(-size.x / 2 + radius, -size.y / 2 + radius), SIMD2(size.x / 2 - radius, -size.y / 2 + radius)]
        var points: [SIMD2<Double>] = []
        for (index, corner) in corners.enumerated() {
            for step in 0...3 {
                let angle = (Double(index) + Double(step) / 3) * .pi / 2
                points.append(center + corner + SIMD2(cos(angle), sin(angle)) * radius)
            }
        }
        return points
    }

    static func circle(center: SIMD2<Double>, radius: Double) -> [SIMD2<Double>] {
        (0..<32).map { step in
            let angle = Double(step) / 32 * 2 * .pi
            return center + SIMD2(cos(angle), sin(angle)) * radius
        }
    }

    private func polygon(_ points: [SIMD2<Double>], z: Double, point: (SIMD3<Double>) -> CGPoint) -> Path {
        var path = Path()
        path.addLines(points.map { point(SIMD3($0.x, $0.y, z)) })
        path.closeSubpath()
        return path
    }

    /// A gray lit from ``light``: brighter facing it, darker away from it.
    private func color(base: Double, normal: SIMD3<Double>) -> Color {
        let diffuse = simd_dot(simd_normalize(normal), Self.light)
        let white = min(max(base + 0.12 * max(diffuse, -0.5), 0), 1)
        return Color(white: white)
    }
}
#endif
