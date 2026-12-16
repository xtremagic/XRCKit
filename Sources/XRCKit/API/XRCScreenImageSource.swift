import CoreGraphics
import Foundation
import ImageIO

/// A picture placed on the screen's 128 × 64 pixels as grey levels, ready to become an ``XRCScreenImage``.
///
/// Converting a picture takes two steps. Placing it — decoding, rotating, scaling, flattening transparency
/// (``Layout``) — is the costly one; turning grey levels into lit and unlit pixels (``Conversion``) is fast.
/// Keep a source to try several conversions, for example while a threshold slider moves:
///
/// ```swift
/// let source = try await XRCScreenImageSource.preparing(cgImage, layout: .init(scaling: .fill))
/// let sharp = try source.image(.init(threshold: 0.6))
/// let soft = try source.image(.photo)
/// ```
///
/// Placement and conversion are deterministic: the same pixels and settings always give the same screen
/// image. Decoding image data, and reducing a picture larger than 2048 pixels on its long side, use the
/// system's image libraries, whose results may differ slightly between system versions. The source
/// picture is never modified. Reducing large pictures first bounds the memory of a conversion to about
/// 100 MB, released when it ends.
public struct XRCScreenImageSource: Hashable, Sendable {
    /// How a picture is placed on the screen.
    public struct Layout: Hashable, Sendable {
        /// How a picture that doesn't have the screen's 2:1 shape fills it. It is always centered.
        @nonexhaustive
        public enum Scaling: Hashable, Sendable, CaseIterable {
            /// The whole picture, as large as fits; the margins take the background.
            case fit
            /// The whole screen covered; the parts of the picture beyond it are cropped.
            case fill
            /// The whole picture on the whole screen, distorted.
            case stretch
            /// One picture pixel per screen pixel, centered on whole pixels; a larger picture is cropped, a
            /// smaller one framed by the background. For pictures drawn for the screen.
            case none
        }

        /// A quarter-turn rotation applied to the picture before it is placed.
        @nonexhaustive
        public enum Rotation: Hashable, Sendable, CaseIterable {
            case none
            /// A quarter turn clockwise: the picture's left edge goes to the top.
            case clockwise
            /// A quarter turn counterclockwise: the picture's right edge goes to the top.
            case counterclockwise
            /// A half turn: upside down.
            case halfTurn
        }

        /// What fills transparent areas, and the margins of a picture that doesn't fill the screen.
        @nonexhaustive
        public enum Transparency: Hashable, Sendable, CaseIterable {
            /// Black: transparent areas and margins stay unlit (unless the conversion inverts the image).
            case black
            /// White: transparent areas and margins are lit (unless the conversion inverts the image).
            case white
            /// Only the shape counts: opaque areas are white and transparent ones black, whatever their
            /// colours. For symbols, glyphs and logos drawn in any colour on a transparent background.
            case shape
        }

        public var scaling: Scaling
        public var rotation: Rotation
        public var transparency: Transparency

        public init(scaling: Scaling = .fit, rotation: Rotation = .none, transparency: Transparency = .black) {
            self.scaling = scaling
            self.rotation = rotation
            self.transparency = transparency
        }
    }

    /// How grey levels become lit and unlit pixels.
    public struct Conversion: Hashable, Sendable {
        /// How the grey levels between the lit and unlit pixels are rendered.
        @nonexhaustive
        public enum Dithering: Hashable, Sendable, CaseIterable {
            /// A plain threshold: sharp edges, for symbols, drawings, text and codes.
            case none
            /// Floyd–Steinberg error diffusion: the whole error of each pixel is spread to its neighbours,
            /// for smooth gradients in photos.
            case floydSteinberg
            /// Atkinson error diffusion: three quarters of the error is spread, for more contrast and less
            /// noise in dark and light areas.
            case atkinson
        }

        /// The grey level, from 0 (black) to 1 (white), at and above which a pixel is lit; when
        /// ``isInverted``, a pixel is lit when its level is at or below `1 − threshold`. With dithering,
        /// the level around which errors are spread.
        public var threshold: Double
        public var dithering: Dithering
        /// Lights the dark areas instead of the light ones.
        public var isInverted: Bool
        /// Keeps lines thinner than a screen pixel: a pixel takes the lightest level it covers (the darkest
        /// when inverted) instead of their average. For line drawings scaled down; it thickens other
        /// pictures.
        public var keepsThinLines: Bool

        public init(threshold: Double = 0.5, dithering: Dithering = .none, isInverted: Bool = false,
                    keepsThinLines: Bool = false) {
            self.threshold = threshold
            self.dithering = dithering
            self.isInverted = isInverted
            self.keepsThinLines = keepsThinLines
        }

        /// A plain threshold at mid-grey: the default, for symbols, drawings, text and codes.
        public static let drawing = Conversion()
        /// Floyd–Steinberg dithering at mid-grey, for photos.
        public static let photo = Conversion(dithering: .floydSteinberg)
        /// A plain threshold that keeps thin lines, for line drawings scaled down.
        public static let lineArt = Conversion(keepsThinLines: true)
    }

    /// The longest side a picture keeps before it is placed; larger ones are reduced first.
    public static let maximumSourceSide = 2048

    /// The layout the source was placed with.
    public let layout: Layout
    /// The average grey level of each screen pixel, row by row from the top-left corner (0 black, 1 white).
    public let levels: [Float]
    /// The lightest and darkest grey level each screen pixel covers.
    let lightest: [Float]
    let darkest: [Float]

    /// Grey levels already placed on the screen: ``XRCScreenImage/pixelCount`` values from 0 (black) to 1
    /// (white), row by row from the top-left corner.
    /// - Throws: ``XRCError/invalidArgument(_:)`` unless there are exactly 8192 values, all within 0…1.
    public init(levels: [Float]) throws(XRCError) {
        guard levels.count == XRCScreenImage.pixelCount else {
            throw .invalidArgument("a screen image source holds exactly \(XRCScreenImage.pixelCount) grey levels, not \(levels.count)")
        }
        guard levels.allSatisfy({ (0...1).contains($0) }) else {
            throw .invalidArgument("grey levels are between 0 and 1")
        }
        self.layout = Layout(scaling: .none)
        self.levels = levels
        self.lightest = levels
        self.darkest = levels
    }

    /// Places a picture on the screen.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if the picture can't be drawn.
    public init(_ image: CGImage, layout: Layout = .init()) throws(XRCError) {
        let picture = try Picture(image)
        self.init(picture.rotated(layout.rotation), layout: layout)
    }

    /// Decodes image file data (PNG, JPEG, HEIC…), turned upright from its orientation metadata, and places
    /// it on the screen.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if the data isn't an image that can be decoded.
    public init(imageData: Data, layout: Layout = .init()) throws(XRCError) {
        guard let image = Self.decode(imageData) else {
            throw .invalidArgument("the data isn't an image that can be decoded")
        }
        try self.init(image, layout: layout)
    }

    /// Places a picture on the screen away from the calling actor (see ``init(_:layout:)-(CGImage,_)``).
    @concurrent
    public static func preparing(_ image: CGImage, layout: Layout = .init()) async throws(XRCError) -> XRCScreenImageSource {
        try XRCScreenImageSource(image, layout: layout)
    }

    /// Decodes and places image file data away from the calling actor (see ``init(imageData:layout:)``).
    @concurrent
    public static func preparing(imageData: Data, layout: Layout = .init()) async throws(XRCError) -> XRCScreenImageSource {
        try XRCScreenImageSource(imageData: imageData, layout: layout)
    }

    /// The screen image for `conversion`. Fast: no decoding or scaling.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if the threshold isn't within 0…1; it is never clamped.
    public func image(_ conversion: Conversion = .init()) throws(XRCError) -> XRCScreenImage {
        guard (0...1).contains(conversion.threshold) else {
            throw .invalidArgument("the threshold is between 0 and 1, not \(conversion.threshold)")
        }
        let width = XRCScreenImage.width, height = XRCScreenImage.height
        let base = conversion.keepsThinLines ? (conversion.isInverted ? darkest : lightest) : levels
        var values = conversion.isInverted ? base.map { 1 - $0 } : base
        let threshold = Float(conversion.threshold)
        let weights = Self.diffusion(conversion.dithering)
        return XRCScreenImage { x, y in
            let index = y * width + x
            let value = values[index]
            let isLit = value >= threshold
            if !weights.isEmpty {
                let error = value - (isLit ? 1 : 0)
                for (dx, dy, weight) in weights {
                    let nx = x + dx, ny = y + dy
                    guard (0..<width).contains(nx), ny < height else { continue }
                    values[ny * width + nx] += error * weight
                }
            }
            return isLit
        }
    }

    /// The grey levels as a 128 × 64 grey picture, for a preview of what is converted.
    public func makeCGImage() -> CGImage {
        GrayBitmap.makeImage(levels.map { UInt8(($0 * 255).rounded()) }, width: XRCScreenImage.width, height: XRCScreenImage.height)
    }

    // MARK: Placement

    private init(_ picture: Picture, layout: Layout) {
        self.layout = layout
        let width = XRCScreenImage.width, height = XRCScreenImage.height
        let background: Float = layout.transparency == .white ? 1 : 0
        let source = picture.levels(layout.transparency)
        let rect = Self.rect(width: picture.width, height: picture.height, scaling: layout.scaling)
        let columns = Self.coverage(screenPixels: width, origin: rect.minX, length: rect.width, sourcePixels: picture.width)
        let rows = Self.coverage(screenPixels: height, origin: rect.minY, length: rect.height, sourcePixels: picture.height)
        var levels = [Float](repeating: 0, count: width * height)
        var lightest = levels, darkest = levels
        for y in 0..<height {
            let rowWeights = rows[y]
            for x in 0..<width {
                let columnWeights = columns[x]
                var sum: Float = 0, covered: Float = 0
                var light: Float = 0, dark: Float = 1
                for (sourceY, rowWeight) in rowWeights {
                    let rowStart = sourceY * picture.width
                    for (sourceX, columnWeight) in columnWeights {
                        let level = source[rowStart + sourceX]
                        let weight = rowWeight * columnWeight
                        sum += level * weight
                        covered += weight
                        light = max(light, level)
                        dark = min(dark, level)
                    }
                }
                // The part of the pixel outside the picture shows the background.
                let outside = max(1 - covered, 0)
                if outside > 0.0001 {
                    sum += background * outside
                    light = max(light, background)
                    dark = min(dark, background)
                }
                let index = y * width + x
                levels[index] = Self.snapped(sum)
                lightest[index] = light
                darkest[index] = dark
            }
        }
        self.levels = levels
        self.lightest = lightest
        self.darkest = darkest
    }

    /// A level in 0…1; sums within rounding of black or white are exactly black or white, so that a
    /// white area stays lit at threshold 1.
    static func snapped(_ level: Float) -> Float {
        if level <= 0.00001 { return 0 }
        if level >= 0.99999 { return 1 }
        return level
    }

    /// Where a picture of `width` × `height` lands, in screen pixels; centered.
    static func rect(width: Int, height: Int, scaling: Layout.Scaling) -> CGRect {
        let screen = CGSize(width: XRCScreenImage.width, height: XRCScreenImage.height)
        let size = CGSize(width: width, height: height)
        let scale: CGFloat
        switch scaling {
        case .stretch: return CGRect(origin: .zero, size: screen)
        case .fit: scale = min(screen.width / size.width, screen.height / size.height)
        case .fill: scale = max(screen.width / size.width, screen.height / size.height)
        case .none: scale = 1
        }
        let drawn = CGSize(width: size.width * scale, height: size.height * scale)
        var origin = CGPoint(x: (screen.width - drawn.width) / 2, y: (screen.height - drawn.height) / 2)
        // Pixel for pixel: on whole pixels, the extra one to the right and below when the margins differ.
        if scaling == .none { origin = CGPoint(x: origin.x.rounded(.down), y: origin.y.rounded(.down)) }
        return CGRect(origin: origin, size: drawn)
    }

    /// For each screen pixel along one axis, the picture pixels it covers and the share of the screen pixel
    /// each one covers (a box filter). Shares add up to less than 1 where the screen pixel is partly outside
    /// the picture.
    static func coverage(screenPixels: Int, origin: CGFloat, length: CGFloat, sourcePixels: Int) -> [[(Int, Float)]] {
        let sourcePerScreen = Double(sourcePixels) / Double(length)
        return (0..<screenPixels).map { pixel in
            let start = (Double(pixel) - Double(origin)) * sourcePerScreen
            let end = start + sourcePerScreen
            var weights: [(Int, Float)] = []
            var sourcePixel = max(Int(start.rounded(.down)), 0)
            while sourcePixel < sourcePixels, Double(sourcePixel) < end {
                let overlap = min(end, Double(sourcePixel + 1)) - max(start, Double(sourcePixel))
                if overlap > 1e-9 {
                    weights.append((sourcePixel, Float(overlap / sourcePerScreen)))
                }
                sourcePixel += 1
            }
            return weights
        }
    }

    /// Error diffusion: neighbour offsets (right and below) and the share of the error each receives.
    private static func diffusion(_ dithering: Conversion.Dithering) -> [(Int, Int, Float)] {
        switch dithering {
        case .none: []
        case .floydSteinberg: [(1, 0, 7 / 16), (-1, 1, 3 / 16), (0, 1, 5 / 16), (1, 1, 1 / 16)]
        case .atkinson: [(1, 0, 1 / 8), (2, 0, 1 / 8), (-1, 1, 1 / 8), (0, 1, 1 / 8), (1, 1, 1 / 8), (0, 2, 1 / 8)]
        }
    }

    /// An upright decode, reduced to ``maximumSourceSide``.
    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSourceSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// A picture as premultiplied grey levels and opacity, at most 2048 pixels on its long side.
struct Picture {
    let width: Int
    let height: Int
    /// Grey level multiplied by opacity, 0…1.
    let gray: [Float]
    /// Opacity, 0…1.
    let alpha: [Float]

    init(width: Int, height: Int, gray: [Float], alpha: [Float]) {
        self.width = width
        self.height = height
        self.gray = gray
        self.alpha = alpha
    }

    init(_ image: CGImage) throws(XRCError) {
        guard image.width > 0, image.height > 0 else { throw .invalidArgument("the image has no pixels") }
        let longest = max(image.width, image.height)
        let scale = min(1, Double(XRCScreenImageSource.maximumSourceSide) / Double(longest))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw .invalidArgument("the image can't be drawn")
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        // Copied pixel for pixel; only a picture reduced to 2048 pixels is resampled.
        context.interpolationQuality = scale < 1 ? .high : .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { throw .invalidArgument("the image can't be drawn") }
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var gray = [Float](repeating: 0, count: width * height)
        var alpha = gray
        // The bitmap's first row is the top of the picture.
        for index in 0..<(width * height) {
            let r = Float(bytes[index * 4]), g = Float(bytes[index * 4 + 1]), b = Float(bytes[index * 4 + 2])
            gray[index] = min((0.2126 * r + 0.7152 * g + 0.0722 * b) / 255, 1)
            alpha[index] = Float(bytes[index * 4 + 3]) / 255
        }
        self.init(width: width, height: height, gray: gray, alpha: alpha)
    }

    /// Grey levels with transparency resolved.
    func levels(_ transparency: XRCScreenImageSource.Layout.Transparency) -> [Float] {
        switch transparency {
        case .black: gray
        case .white: zip(gray, alpha).map { min($0 + 1 - $1, 1) }
        case .shape: alpha
        }
    }

    func rotated(_ rotation: XRCScreenImageSource.Layout.Rotation) -> Picture {
        switch rotation {
        case .none:
            return self
        case .halfTurn:
            return Picture(width: width, height: height, gray: gray.reversed(), alpha: alpha.reversed())
        case .clockwise, .counterclockwise:
            // The new picture is `height` wide and `width` tall.
            var newGray = [Float](repeating: 0, count: gray.count), newAlpha = newGray
            for y in 0..<height {
                for x in 0..<width {
                    let (nx, ny) = rotation == .clockwise ? (height - 1 - y, x) : (y, width - 1 - x)
                    newGray[ny * height + nx] = gray[y * width + x]
                    newAlpha[ny * height + nx] = alpha[y * width + x]
                }
            }
            return Picture(width: height, height: width, gray: newGray, alpha: newAlpha)
        }
    }
}
