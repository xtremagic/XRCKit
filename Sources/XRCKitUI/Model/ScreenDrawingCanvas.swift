#if os(iOS)
import CoreGraphics
import XRCKit

/// The drawing's coordinate space: a fixed 512 × 256 pt canvas, 4 pt per pixel of the remote's 128 × 64
/// screen, whatever the size it is shown at. Strokes are stored in these coordinates, so a drawing doesn't
/// depend on the device or the layout.
enum ScreenDrawingCanvas {
    static let pointsPerPixel: CGFloat = 4
    static let size = CGSize(width: CGFloat(XRCScreenImage.width) * pointsPerPixel,
                             height: CGFloat(XRCScreenImage.height) * pointsPerPixel)
    static let bounds = CGRect(origin: .zero, size: size)
    /// Width over height: the screen's 2:1.
    static let aspectRatio = size.width / size.height

    /// Line widths offered, in screen pixels.
    static let lineWidths = [1, 2, 3, 4, 6]
    static let defaultLineWidth = 2

    /// The pen width that draws `pixels` screen pixels, in canvas points.
    static func penWidth(pixels: Int) -> CGFloat {
        CGFloat(pixels) * pointsPerPixel
    }

    /// The eraser's width in screen pixels: wider than the line, so that it is easy to aim, and at least 8 px,
    /// so that it stays within PencilKit's minimum on the narrowest screen.
    static func eraserPixels(lineWidth: Int) -> Int {
        max(8, lineWidth * 2 + 4)
    }

    /// The eraser's width in canvas points.
    static func eraserWidth(lineWidth: Int) -> CGFloat {
        CGFloat(eraserPixels(lineWidth: lineWidth)) * pointsPerPixel
    }
}
#endif
