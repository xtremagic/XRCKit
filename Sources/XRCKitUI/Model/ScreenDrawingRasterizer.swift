#if os(iOS)
import PencilKit
import UIKit
import XRCKit

/// Turns a drawing into the screen image through XRCKit's own conversion (`XRCScreenImageSource`): the
/// drawing is rendered in grey levels at the canvas's size, then averaged down to the screen's pixels.
enum ScreenDrawingRasterizer {
    /// A screen pixel is lit when ink covers at least this share of it, so that a 1-pixel line drawn between
    /// two pixel rows still lights one of them. A plain threshold, no dithering: the drawing is black and white.
    static let inkCoverageThreshold = 0.25

    /// The drawing as the remote shows it, ink lit, away from the calling actor.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if the drawing couldn't be rendered.
    @concurrent
    static func inkImage(of drawing: PKDrawing) async throws(XRCError) -> XRCScreenImage {
        try inkImageNow(of: drawing)
    }

    /// The same, on the calling thread.
    static func inkImageNow(of drawing: PKDrawing) throws(XRCError) -> XRCScreenImage {
        guard !drawing.strokes.isEmpty else { return .blank }
        guard let gray = grayImage(of: drawing) else {
            throw .invalidArgument("the drawing couldn't be rendered")
        }
        let source = try XRCScreenImageSource(gray, layout: .init(scaling: .stretch))
        // Dark ink on white: the inverted conversion compares the ink's coverage with the threshold.
        return try source.image(.init(threshold: inkCoverageThreshold, dithering: .none, isInverted: true))
    }

    /// The drawing at the canvas's 512 × 256 pixels (16 samples per screen pixel): black ink on white, in the
    /// light appearance (PencilKit lightens black ink in the dark appearance). Strokes past the canvas's edges
    /// are cut.
    static func grayImage(of drawing: PKDrawing) -> CGImage? {
        let size = ScreenDrawingCanvas.size
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        var image: CGImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let ink = drawing.image(from: ScreenDrawingCanvas.bounds, scale: 1)
            image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                ink.draw(in: CGRect(origin: .zero, size: size))
            }.cgImage
        }
        return image
    }
}
#endif
