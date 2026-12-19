#if os(iOS)
import CoreGraphics
import Foundation
import ImageIO
import PencilKit
import XRCKit

/// Reads drawings saved in file format 2, an earlier format written by development builds,
/// and turns each into an ordinary PencilKit drawing that lights exactly the same screen pixels.
///
/// Format 2 is `{"format": 2, "background"?, "strokes", "lineWidth", "isInverted"}`: `background` is a
/// 512 × 256 grey PNG in Base64 (black ink on white, first row at the top), `strokes` are
/// `{"tool": "pen" | "eraser", "width", "points": [x0, y0, x1, y1, …]}` in canvas points
/// (``ScreenDrawingCanvas``), drawn in order, an eraser stroke painting white over what is below it.
///
/// Only what is needed to read such a file is kept here, with the format's own rendering, unchanged: the
/// background averaged 4 × 4 to the screen's grey levels, the strokes drawn over them antialiased straight at the
/// screen's 128 × 64 pixels with round caps and joins, then XRCKit's plain threshold at a quarter of ink
/// coverage. That 128 × 64 image is the one such a file stands for.
///
/// The image becomes PencilKit strokes at the screen's resolution: one black stroke one screen pixel wide per
/// horizontal run of lit pixels, through the runs' pixel centres, so that ``ScreenDrawingRasterizer`` gives the
/// image back exactly. The result can be drawn over, erased and undone like any drawing.
enum LegacyCanvasDrawing {
    /// The format number these files carry.
    static let format = 2
    /// Format 2's threshold: a screen pixel is lit when ink covers at least a quarter of it.
    static let inkCoverageThreshold = 0.25

    /// A format-2 file, decoded.
    struct File: Decodable, Sendable {
        var format: Int
        /// The background's PNG data, if any.
        var background: Data?
        var strokes: [Stroke]
        /// In screen pixels.
        var lineWidth: Int
        var isInverted: Bool
    }

    struct Stroke: Decodable, Sendable {
        enum Tool: String, Decodable, Sendable {
            case pen, eraser
        }

        var tool: Tool
        /// The line's diameter, in canvas points.
        var width: CGFloat
        /// In canvas points, in the order they were drawn; a single point is a dot.
        var points: [CGPoint]

        private enum CodingKeys: String, CodingKey {
            case tool, width, points
        }

        init(tool: Tool, width: CGFloat, points: [CGPoint]) {
            self.tool = tool
            self.width = width
            self.points = points
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            tool = try container.decode(Tool.self, forKey: .tool)
            width = try container.decode(Double.self, forKey: .width)
            guard width.isFinite, width > 0 else {
                throw DecodingError.dataCorruptedError(forKey: .width, in: container, debugDescription: "invalid width")
            }
            let values = try container.decode([Double].self, forKey: .points)
            guard !values.isEmpty, values.count.isMultiple(of: 2), values.allSatisfy(\.isFinite) else {
                throw DecodingError.dataCorruptedError(forKey: .points, in: container, debugDescription: "invalid coordinates")
            }
            points = stride(from: 0, to: values.count, by: 2).map { CGPoint(x: values[$0], y: values[$0 + 1]) }
        }
    }

    enum Failure: Error, Equatable {
        /// The background isn't a 512 × 256 PNG.
        case invalidBackground
        /// Core Graphics couldn't draw.
        case rendering
    }

    /// The `format` a JSON file declares, or `nil` if it declares none (format 1, PencilKit's, has none).
    static func declaredFormat(of data: Data) -> Int? {
        struct Probe: Decodable { var format: Int? }
        return (try? JSONDecoder().decode(Probe.self, from: data))?.format
    }

    /// The screen image `file` stands for, ink lit (before ``File/isInverted`` applies).
    static func inkImage(of file: File) throws(Failure) -> XRCScreenImage {
        // Format 2 lights nothing without a background or a pen stroke.
        guard file.background != nil || file.strokes.contains(where: { $0.tool == .pen }) else { return .blank }
        let width = XRCScreenImage.width, height = XRCScreenImage.height
        var bytes: [UInt8]
        if let png = file.background {
            guard let levels = backgroundScreenLevels(png) else { throw .invalidBackground }
            bytes = levels
        } else {
            bytes = [UInt8](repeating: 255, count: width * height)
        }
        let isDrawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // Core Graphics counts y upwards from the bitmap's last row; format 2 downwards.
            let scale = 1 / ScreenDrawingCanvas.pointsPerPixel
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            for stroke in file.strokes {
                draw(stroke, in: context, color: CGColor(gray: stroke.tool == .pen ? 0 : 1, alpha: 1))
            }
            return true
        }
        guard isDrawn else { throw .rendering }
        do {
            let source = try XRCScreenImageSource(levels: bytes.map { Float($0) / 255 })
            return try source.image(.init(threshold: inkCoverageThreshold, dithering: .none, isInverted: true))
        } catch {
            throw .rendering
        }
    }

    /// A PencilKit drawing that lights exactly `image`'s lit pixels: one stroke per horizontal run of them.
    static func drawing(lighting image: XRCScreenImage) -> PKDrawing {
        var strokes: [PKStroke] = []
        for y in 0..<XRCScreenImage.height {
            var x = 0
            while x < XRCScreenImage.width {
                guard image[x, y] else {
                    x += 1
                    continue
                }
                let start = x
                while x < XRCScreenImage.width, image[x, y] { x += 1 }
                strokes.append(stroke(row: y, columns: start..<x))
            }
        }
        return PKDrawing(strokes: strokes)
    }

    /// The ink used for converted pixels: a constant width, whatever the speed or the force.
    static let ink = PKInk(.monoline, color: .black)

    // MARK: Private

    /// A stroke one screen pixel wide through the centres of the pixels of `columns` on row `row`: its round caps
    /// end at the run's outer edges, so it covers the run and nothing beside it.
    private static func stroke(row: Int, columns: Range<Int>) -> PKStroke {
        let unit = ScreenDrawingCanvas.pointsPerPixel
        let size = CGSize(width: unit, height: unit)
        let y = (CGFloat(row) + 0.5) * unit
        var xs = columns.map { (CGFloat($0) + 0.5) * unit }
        if xs.count == 1 {
            // PencilKit draws nothing for a path of no length: a single pixel is a segment of 1/4 pixel around
            // its centre. Its caps reach 1/8 pixel into the unlit pixels beside it, covering under 6 % of them.
            xs = [xs[0] - unit / 8, xs[0] + unit / 8]
        }
        let points = xs.enumerated().map { index, x in
            PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: TimeInterval(index) * 0.01, size: size,
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: .distantPast))
    }

    /// The background at the screen's 128 × 64 pixels: each the rounded average of the 4 × 4 picture pixels it
    /// covers. `nil` unless `png` is a 512 × 256 picture.
    private static func backgroundScreenLevels(_ png: Data) -> [UInt8]? {
        let width = Int(ScreenDrawingCanvas.size.width), height = Int(ScreenDrawingCanvas.size.height)
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let picture = CGImageSourceCreateImageAtIndex(source, 0, nil),
              picture.width == width, picture.height == height else { return nil }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        let factor = Int(ScreenDrawingCanvas.pointsPerPixel)
        let screenWidth = width / factor, screenHeight = height / factor
        var levels = [UInt8](repeating: 255, count: screenWidth * screenHeight)
        for y in 0..<screenHeight {
            for x in 0..<screenWidth {
                var sum = 0
                for row in 0..<factor {
                    let start = (y * factor + row) * width + x * factor
                    for column in 0..<factor { sum += Int(pixels[start + column]) }
                }
                levels[y * screenWidth + x] = UInt8((Double(sum) / Double(factor * factor)).rounded())
            }
        }
        return levels
    }

    /// A stroke as format 2 draws it: a filled circle for a single point, otherwise a polyline with round caps
    /// and joins.
    private static func draw(_ stroke: Stroke, in context: CGContext, color: CGColor) {
        guard let first = stroke.points.first else { return }
        let width = stroke.width
        context.saveGState()
        defer { context.restoreGState() }
        if stroke.points.count == 1 {
            context.setFillColor(color)
            context.fillEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width))
            return
        }
        context.setStrokeColor(color)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.addLines(between: stroke.points)
        context.strokePath()
    }
}
#endif
