import CoreGraphics
import Foundation

#if canImport(UIKit)
import UIKit

extension XRCScreenImageSource {
    /// Places a `UIImage` on the screen, drawn upright from its orientation: a photo, an asset of your app's
    /// catalog, a symbol or a rendered view.
    ///
    /// A symbol image is drawn at its point size: configure a large one first, and use
    /// ``Layout/Transparency/shape`` to light it whatever its colour:
    ///
    /// ```swift
    /// let spade = UIImage(systemName: "suit.spade.fill",
    ///                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 120))!
    /// let source = try XRCScreenImageSource(spade, layout: .init(transparency: .shape))
    /// ```
    /// - Throws: ``XRCError/invalidArgument(_:)`` if the image has no pixels or can't be drawn.
    public init(_ image: UIImage, layout: Layout = .init()) throws(XRCError) {
        try self.init(Self.cgImage(of: image), layout: layout)
    }

    /// Places a `UIImage` on the screen away from the calling actor (see ``init(_:layout:)-(UIImage,_)``).
    @concurrent
    public static func preparing(_ image: UIImage, layout: Layout = .init()) async throws(XRCError) -> XRCScreenImageSource {
        try XRCScreenImageSource(image, layout: layout)
    }

    /// The image's pixels upright, at most ``maximumSourceSide`` on the long side.
    static func cgImage(of image: UIImage) throws(XRCError) -> CGImage {
        if image.imageOrientation == .up, !image.isSymbolImage, let cgImage = image.cgImage { return cgImage }
        let points = image.size
        guard points.width > 0, points.height > 0 else { throw .invalidArgument("the image has no pixels") }
        var scale = image.scale
        let longest = max(points.width, points.height) * scale
        if longest > CGFloat(maximumSourceSide) { scale *= CGFloat(maximumSourceSide) / longest }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        format.preferredRange = .standard
        let rendered = UIGraphicsImageRenderer(size: points, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: points))
        }
        guard let cgImage = rendered.cgImage else { throw .invalidArgument("the image can't be drawn") }
        return cgImage
    }
}

extension XRCScreenImage {
    /// Converts a `UIImage` in one step (see ``XRCScreenImageSource/init(_:layout:)-(UIImage,_)``).
    public init(_ image: UIImage, layout: XRCScreenImageSource.Layout = .init(),
                conversion: XRCScreenImageSource.Conversion = .init()) throws(XRCError) {
        self = try XRCScreenImageSource(image, layout: layout).image(conversion)
    }

    /// Converts a `UIImage` in one step, away from the calling actor.
    @concurrent
    public static func converting(_ image: UIImage, layout: XRCScreenImageSource.Layout = .init(),
                                  conversion: XRCScreenImageSource.Conversion = .init()) async throws(XRCError) -> XRCScreenImage {
        try XRCScreenImage(image, layout: layout, conversion: conversion)
    }

    /// The image as the screen shows it, 128 × 64 pixels, for a preview (see ``makeCGImage(lit:unlit:)``).
    public func makeUIImage(lit: Double = 1, unlit: Double = 0) -> UIImage {
        UIImage(cgImage: makeCGImage(lit: lit, unlit: unlit))
    }
}
#endif

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit

extension XRCScreenImageSource {
    /// Places an `NSImage` on the screen, at its best representation.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if the image has no pixels or can't be drawn.
    public init(_ image: NSImage, layout: Layout = .init()) throws(XRCError) {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw .invalidArgument("the image can't be drawn")
        }
        try self.init(cgImage, layout: layout)
    }
}

extension XRCScreenImage {
    /// Converts an `NSImage` in one step (see ``XRCScreenImageSource/init(_:layout:)-(NSImage,_)``).
    public init(_ image: NSImage, layout: XRCScreenImageSource.Layout = .init(),
                conversion: XRCScreenImageSource.Conversion = .init()) throws(XRCError) {
        self = try XRCScreenImageSource(image, layout: layout).image(conversion)
    }
}
#endif
