#if os(iOS)
import Foundation
import simd
import Testing
@testable import XRCKitUI

/// The figure's projection: at the reference attitude (lying flat, top away from the viewer) the remote's long
/// axis is vertical on screen and its outline symmetric; a turn around the vertical turns it on screen by the
/// expected angle; after Reset Orientation, real readings give the same picture.
@MainActor
struct RemoteFigureGeometryTests {
    typealias Script = RemoteAttitudeEstimatorTests.Script

    static let identity = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    /// Pure arithmetic on design points (the figure is about 150 points long): rounding stays far below this,
    /// itself a billionth of a pixel.
    static let exact = 1e-9
    /// A synthetic gyroscope offset at rest (°/s), as large as remotes show.
    static let restOffset = SIMD3<Double>(-6.0, 5.0, 4.0)

    static func quaternion(degrees: Double, around axis: SIMD3<Double>) -> simd_quatd {
        simd_quatd(angle: degrees * .pi / 180, axis: simd_normalize(axis))
    }

    /// The angle of the remote's long axis on screen, from bottom to top, in degrees: 0 when its top points
    /// straight up the screen, positive when it leans to the right.
    static func longAxisAngle(_ rotation: simd_quatd) -> Double {
        let (top, bottom) = longAxis(rotation)
        return atan2(top.x - bottom.x, top.y - bottom.y) * 180 / .pi
    }

    /// The projected ends of the long axis, through the body's center.
    static func longAxis(_ rotation: simd_quatd) -> (top: SIMD3<Double>, bottom: SIMD3<Double>) {
        let half = RemoteFigureRenderer.length / 2
        return (RemoteFigureRenderer.project(SIMD3(0, half, 0), rotation: rotation),
                RemoteFigureRenderer.project(SIMD3(0, -half, 0), rotation: rotation))
    }

    // MARK: Neutral attitude (rendering only)

    @Test func atTheReferenceTheLongAxisIsVertical() {
        let (top, bottom) = Self.longAxis(Self.identity)
        #expect(abs(top.x - bottom.x) < Self.exact, "top x \(top.x), bottom x \(bottom.x)")
        #expect(abs(top.x) < Self.exact && abs(bottom.x) < Self.exact, "centered on the figure")
        #expect(top.y > bottom.y, "the top is up the screen")
        // The same on the face, where the button and the screen are drawn.
        let z = RemoteFigureRenderer.thickness / 2
        let button = RemoteFigureRenderer.project(SIMD3(RemoteFigureRenderer.buttonCenter, z), rotation: Self.identity)
        let screen = RemoteFigureRenderer.project(SIMD3(RemoteFigureRenderer.screenCenter, z), rotation: Self.identity)
        #expect(abs(button.x - screen.x) < Self.exact, "button and screen aligned vertically")
        #expect(button.y > screen.y, "the screen below the button")
    }

    @Test func atTheReferenceTheOutlineIsSymmetric() {
        let z = RemoteFigureRenderer.thickness / 2
        for (point, normal) in RemoteFigureRenderer.outline {
            for depth in [z, -z] {
                let p = RemoteFigureRenderer.project(SIMD3(point.x, point.y, depth), rotation: Self.identity)
                let mirror = RemoteFigureRenderer.project(SIMD3(-point.x, point.y, depth), rotation: Self.identity)
                #expect(abs(p.x + mirror.x) < Self.exact && abs(p.y - mirror.y) < Self.exact)
            }
            // The edge pieces turned toward the viewer are the same on both sides.
            let transform = RemoteFigureRenderer.transform(Self.identity)
            let facing = (transform * SIMD3(normal.x, normal.y, 0)).z
            let mirrorFacing = (transform * SIMD3(-normal.x, normal.y, 0)).z
            #expect(abs(facing - mirrorFacing) < Self.exact)
        }
        // The thickness shows, at the near (bottom) edge only.
        let transform = RemoteFigureRenderer.transform(Self.identity)
        #expect((transform * SIMD3(0, -1, 0)).z > 0.5)
        #expect((transform * SIMD3(0, 1, 0)).z < 0)
        #expect(abs((transform * SIMD3(1, 0, 0)).z) < Self.exact && abs((transform * SIMD3(-1, 0, 0)).z) < Self.exact)
    }

    /// Mirrored pieces get the same shade: no side looks darker, which would read as a turn.
    @Test func atTheReferenceTheLightingIsSymmetric() {
        let transform = RemoteFigureRenderer.transform(Self.identity)
        let light = RemoteFigureRenderer.light
        for (_, normal) in RemoteFigureRenderer.outline {
            let a = simd_dot(transform * SIMD3(normal.x, normal.y, 0), light)
            let b = simd_dot(transform * SIMD3(-normal.x, normal.y, 0), light)
            #expect(abs(a - b) < Self.exact)
        }
        // Edge-on sides have no area: neither is drawn.
        #expect(abs((transform * SIMD3(1, 0, 0)).z) < RemoteFigureRenderer.edgeOn)
    }

    @Test func theCameraOnlyLooksDown() {
        let camera = RemoteFigureRenderer.camera
        // The room's x is the screen's x: no turn around the vertical, no roll.
        let x = camera * SIMD3(1, 0, 0)
        #expect(abs(x.x - 1) < Self.exact && abs(x.y) < Self.exact && abs(x.z) < Self.exact)
        let forward = camera * SIMD3(0, 1, 0)
        #expect(abs(forward.x) < Self.exact && forward.y > 0)
    }

    // MARK: Known headings

    /// Turned by `heading` around the vertical (counterclockwise seen from above), the top points to
    /// (−sin h, cos h) in the room, drawn at (−sin h, cos h · sin elevation).
    @Test(arguments: [0.0, 45, -45, 90, -90, 180, 360])
    func aKnownHeadingIsDrawnAtTheExpectedAngle(heading: Double) {
        let rotation = Self.quaternion(degrees: heading, around: SIMD3(0, 0, 1))
        let h = heading * .pi / 180
        let e = RemoteFigureRenderer.elevation * .pi / 180
        let expected = atan2(-sin(h), cos(h) * sin(e)) * 180 / .pi
        let angle = Self.longAxisAngle(rotation)
        var difference = (angle - expected).truncatingRemainder(dividingBy: 360)
        if difference > 180 { difference -= 360 } else if difference < -180 { difference += 360 }
        #expect(abs(difference) < 1e-6, "heading \(heading): \(angle)° on screen, expected \(expected)°")
        switch heading {
        case 0, 360: #expect(abs(angle) < 1e-6)
        case 45: #expect(angle < 0, "turned left: the top leans left")
        case -45: #expect(angle > 0, "turned right: the top leans right")
        case 90: #expect(abs(angle + 90) < 1e-6)
        case -90: #expect(abs(angle - 90) < 1e-6)
        default: #expect(abs(abs(angle) - 180) < 1e-6, "the top points down the screen")
        }
    }

    // MARK: Real readings, then Reset Orientation

    /// Readings of the real unit's offset and noise, on a table tilted by a fraction of a degree.
    static func tableScript() -> Script {
        var script = Script(starting: (quaternion(degrees: 0.6, around: SIMD3(1, 0, 0))
            * quaternion(degrees: 0.4, around: SIMD3(0, 1, 0))).normalized)
        script.offset = restOffset
        script.noise = 0.2
        return script
    }

    @Test func stillOnATableTheFigureStaysStraight() throws {
        var script = Self.tableScript()
        script.hold(1.5)
        let first = try #require(script.estimator.rotation)
        #expect(abs(Self.longAxisAngle(first)) < 0.01, "first reading: \(Self.longAxisAngle(first))°")
        script.hold(60)
        let later = try #require(script.estimator.rotation)
        #expect(abs(Self.longAxisAngle(later)) < 0.5, "after a minute: \(Self.longAxisAngle(later))°")
        #expect(abs(script.estimator.turned) < 0.5)
    }

    @Test func aTurnThenResetIsStraightAgain() throws {
        var script = Self.tableScript()
        script.hold(1.5)
        script.rotate(around: SIMD3(0, 0, 1), degrees: 70, over: 1)
        script.hold(1)
        let turned = try #require(script.estimator.rotation)
        #expect(abs(Self.longAxisAngle(turned)) > 45, "the figure turned with the remote")
        script.estimator.resetHeading()
        let reset = try #require(script.estimator.rotation)
        let (top, bottom) = Self.longAxis(reset)
        #expect(abs(top.x - bottom.x) < 0.01, "top x \(top.x), bottom x \(bottom.x)")
        #expect(abs(Self.longAxisAngle(reset)) < 0.01)
        #expect(script.estimator.turned == 0)
        // The table's tilt stays: gravity still sets it.
        let up = reset.inverse.act(SIMD3(0, 0, 1))
        let trueUp = script.truth.inverse.act(SIMD3(0, 0, 1))
        #expect(simd_length(up - trueUp) < 0.01)
    }

    @Test func successiveResetsAreEachStraight() throws {
        var script = Self.tableScript()
        script.hold(1.5)
        for degrees in [37.0, -120, 200, -15, 360] {
            script.rotate(around: SIMD3(0, 0, 1), degrees: degrees, over: 1)
            script.hold(1.2)
            script.estimator.resetHeading()
            let reset = try #require(script.estimator.rotation)
            #expect(abs(Self.longAxisAngle(reset)) < 0.01, "after \(degrees)°: \(Self.longAxisAngle(reset))°")
            #expect(script.estimator.turned == 0)
            // A second reset at once changes nothing.
            script.estimator.resetHeading()
            let again = try #require(script.estimator.rotation)
            #expect(abs(simd_dot(again.vector, reset.vector)) > 1 - 1e-12)
        }
    }

    /// Lying tilted (a book under one end or one side), the long axis stays vertical on screen after a reset,
    /// and the tilt shows: the top rises, or one side drops.
    @Test(arguments: [(8.0, 0.0), (-8, 0), (0, 8), (0, -8), (25, 0)])
    func aTiltedRemoteKeepsItsTiltAndStaysStraight(pitch: Double, roll: Double) throws {
        let tilt = (Self.quaternion(degrees: pitch, around: SIMD3(1, 0, 0))
            * Self.quaternion(degrees: roll, around: SIMD3(0, 1, 0))).normalized
        var script = Script(starting: (Self.quaternion(degrees: 30, around: SIMD3(0, 0, 1)) * tilt).normalized)
        script.offset = Self.restOffset
        script.noise = 0.2
        script.hold(2)
        script.estimator.resetHeading()
        let reset = try #require(script.estimator.rotation)
        #expect(abs(Self.longAxisAngle(reset)) < 0.01, "\(Self.longAxisAngle(reset))°")
        let top = reset.act(SIMD3(0, 1, 0))
        let right = reset.act(SIMD3(1, 0, 0))
        #expect(abs(asin(top.z) * 180 / .pi - pitch) < 0.5, "top rises by the pitch")
        #expect(abs(asin(-right.z) * 180 / .pi - roll) < 0.5, "right side drops by the roll")
    }
}
#endif
