import CoreGraphics
import Foundation

/// A picture for the remote's screen: 128 × 64 pixels, each lit or unlit.
///
/// The screen is monochrome: a pixel is either lit (it glows) or unlit (black). Build an image pixel by
/// pixel, convert one from a `CGImage`, image data or a `UIImage` (``XRCScreenImageSource``), or take a
/// prepared 1024-byte bitmap, then show it with ``XRCScreen/show(_:)-(XRCScreenImage)``:
///
/// ```swift
/// let frame = XRCScreenImage { x, y in x == 0 || y == 0 || x == 127 || y == 63 }   // a border
/// try await remote.screen.show(frame)
///
/// let photo = try await XRCScreenImage.converting(cgImage)                          // any picture
/// try await remote.screen.show(photo)
/// ```
///
/// Coordinates start at the top-left corner, as the screen shows them: `x` from 0 to 127 to the right, `y`
/// from 0 to 63 downwards. An image is a value: what you build, preview (``makeCGImage(lit:unlit:)``) and
/// send are the same pixels.
public struct XRCScreenImage: Hashable, Sendable {
    /// Pixels per row.
    public static let width = 128
    /// Rows.
    public static let height = 64
    /// Pixels in an image.
    public static let pixelCount = width * height
    /// Bytes per row of the screen's bitmap format: 8 pixels per byte.
    public static let bytesPerRow = width / 8
    /// Bytes of an image in the screen's bitmap format (``init(bitmap:)``, ``bitmap``).
    public static let byteCount = bytesPerRow * height

    /// Every pixel unlit.
    public static let blank = XRCScreenImage(bytes: [UInt8](repeating: 0, count: byteCount))
    /// Every pixel lit.
    public static let allLit = XRCScreenImage(bytes: [UInt8](repeating: 0xFF, count: byteCount))

    private var bytes: [UInt8]

    private init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// An image with no lit pixel (``blank``).
    public init() {
        self = .blank
    }

    /// An image whose pixel (`x`, `y`) is lit when `isLit(x, y)` returns true, from the top-left corner.
    public init(isLit: (_ x: Int, _ y: Int) throws -> Bool) rethrows {
        var bytes = [UInt8](repeating: 0, count: Self.byteCount)
        for y in 0..<Self.height {
            for x in 0..<Self.width where try isLit(x, y) {
                bytes[Self.byteIndex(x: x, y: y)] |= Self.mask(x: x)
            }
        }
        self.bytes = bytes
    }

    /// An image from a bitmap already in the screen's format: 1024 bytes, 16 per row from the top row
    /// down, each byte holding 8 pixels from left to right in its bits 0 to 7, a set bit lit. This is the
    /// XBM layout (``bitmap``).
    /// - Throws: ``XRCError/invalidArgument(_:)`` unless `bitmap` holds exactly ``byteCount`` bytes; it is
    ///   never padded or cut.
    public init(bitmap: Data) throws(XRCError) {
        guard bitmap.count == Self.byteCount else {
            throw .invalidArgument("a screen image bitmap holds exactly \(Self.byteCount) bytes, not \(bitmap.count)")
        }
        bytes = [UInt8](bitmap)
    }

    /// The image in the screen's bitmap format: exactly what is sent to the remote (``init(bitmap:)``).
    public var bitmap: Data { Data(bytes) }

    /// Whether pixel (`x`, `y`) is lit. Both coordinates must be on the screen (`0..<128`, `0..<64`).
    public subscript(x: Int, y: Int) -> Bool {
        get {
            precondition(Self.contains(x: x, y: y), "pixel (\(x), \(y)) is outside the 128 × 64 screen")
            return bytes[Self.byteIndex(x: x, y: y)] & Self.mask(x: x) != 0
        }
        set {
            precondition(Self.contains(x: x, y: y), "pixel (\(x), \(y)) is outside the 128 × 64 screen")
            if newValue {
                bytes[Self.byteIndex(x: x, y: y)] |= Self.mask(x: x)
            } else {
                bytes[Self.byteIndex(x: x, y: y)] &= ~Self.mask(x: x)
            }
        }
    }

    /// How many pixels are lit.
    public var litPixelCount: Int { bytes.reduce(0) { $0 + $1.nonzeroBitCount } }

    /// True if no pixel is lit.
    public var isBlank: Bool { bytes.allSatisfy { $0 == 0 } }

    /// The image with every pixel switched: lit pixels unlit and the reverse.
    public func inverted() -> XRCScreenImage {
        XRCScreenImage(bytes: bytes.map { ~$0 })
    }

    /// The image as the screen shows it, 128 × 64 pixels, for a preview: lit pixels in `lit`, unlit ones in
    /// `unlit` (grey levels from 0, black, to 1, white; NaN is black). Scale it up without interpolation to see the pixels,
    /// for example with SwiftUI's `.interpolation(.none)`.
    public func makeCGImage(lit: Double = 1, unlit: Double = 0) -> CGImage {
        func byte(_ level: Double) -> UInt8 { level.isNaN ? 0 : UInt8((min(max(level, 0), 1) * 255).rounded()) }
        let on = byte(lit), off = byte(unlit)
        var gray = [UInt8](repeating: off, count: Self.pixelCount)
        for y in 0..<Self.height {
            for x in 0..<Self.width where self[x, y] {
                gray[y * Self.width + x] = on
            }
        }
        return GrayBitmap.makeImage(gray, width: Self.width, height: Self.height)
    }

    static func contains(x: Int, y: Int) -> Bool {
        (0..<width).contains(x) && (0..<height).contains(y)
    }

    static func byteIndex(x: Int, y: Int) -> Int {
        y * bytesPerRow + x / 8
    }

    static func mask(x: Int) -> UInt8 {
        1 << UInt8(x % 8)
    }
}

extension XRCScreenImage: CustomStringConvertible {
    public var description: String { "XRCScreenImage(\(litPixelCount) lit pixels)" }
}

// MARK: Conversion

extension XRCScreenImage {
    /// Converts a picture in one step: places it on the screen (`layout`), then turns its grey levels into lit
    /// and unlit pixels (`conversion`). Runs on the calling thread; prefer
    /// ``converting(_:layout:conversion:)-(CGImage,_,_)`` from the main actor.
    /// - Throws: ``XRCError/invalidArgument(_:)`` for an image that can't be read.
    public init(_ image: CGImage, layout: XRCScreenImageSource.Layout = .init(),
                conversion: XRCScreenImageSource.Conversion = .init()) throws(XRCError) {
        self = try XRCScreenImageSource(image, layout: layout).image(conversion)
    }

    /// Converts a picture in one step, away from the calling actor (see ``init(_:layout:conversion:)-(CGImage,_,_)``).
    @concurrent
    public static func converting(_ image: CGImage, layout: XRCScreenImageSource.Layout = .init(),
                                  conversion: XRCScreenImageSource.Conversion = .init()) async throws(XRCError) -> XRCScreenImage {
        try XRCScreenImage(image, layout: layout, conversion: conversion)
    }

    /// Converts image file data (PNG, JPEG, HEIC…) in one step, away from the calling actor.
    @concurrent
    public static func converting(imageData: Data, layout: XRCScreenImageSource.Layout = .init(),
                                  conversion: XRCScreenImageSource.Conversion = .init()) async throws(XRCError) -> XRCScreenImage {
        try XRCScreenImageSource(imageData: imageData, layout: layout).image(conversion)
    }
}

/// 8-bit grey bitmaps for previews.
enum GrayBitmap {
    static func makeImage(_ gray: [UInt8], width: Int, height: Int) -> CGImage {
        let provider = CGDataProvider(data: Data(gray) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}
