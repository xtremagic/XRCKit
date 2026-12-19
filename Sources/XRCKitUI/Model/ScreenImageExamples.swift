#if os(iOS)
import CoreGraphics
import CoreImage
import CoreText
import UIKit
import XRCKit

/// Pictures the dashboard draws itself for the remote's screen: original drawings made at run time with Core
/// Graphics, the system font, one SF Symbol and Core Image's QR code generator. Nothing is shipped as a
/// file. The Playing Card example draws any of the 52 cards of a standard deck.
enum ScreenImageExample: String, CaseIterable, Identifiable, Sendable {
    case playingCard, suits, digit, espSymbols, shapes, logo, symbol, qrCode, orientation, checkerboard

    var id: Self { self }

    var title: String {
        switch self {
        case .playingCard: "Playing Card"
        case .suits: "Card Suits"
        case .digit: "Digit"
        case .espSymbols: "ESP Symbols"
        case .shapes: "Shapes"
        case .logo: "Logo"
        case .symbol: "SF Symbol"
        case .qrCode: "QR Code"
        case .orientation: "Orientation Test"
        case .checkerboard: "Checkerboard"
        }
    }

    var systemImage: String {
        switch self {
        case .playingCard: "suit.spade"
        case .suits: "suit.heart"
        case .digit: "7.square"
        case .espSymbols: "star"
        case .shapes: "triangle"
        case .logo: "seal"
        case .symbol: "sparkles"
        case .qrCode: "qrcode"
        case .orientation: "arrow.up.left.and.arrow.down.right"
        case .checkerboard: "checkerboard.rectangle"
        }
    }

    /// What the picture is for, when its title and preview don't say it.
    var summary: String? {
        switch self {
        case .qrCode: "Encodes “XRCKit QR test”. Scanning it from the remote's screen hasn't been tested."
        case .orientation: "Shows whether the screen is flipped or rotated."
        default: nil
        }
    }

    /// The scaling and conversion that suit the picture.
    var layout: XRCScreenImageSource.Layout {
        switch self {
        case .symbol: XRCScreenImageSource.Layout(scaling: .fit, transparency: .shape)
        case .qrCode, .orientation, .checkerboard: XRCScreenImageSource.Layout(scaling: .none)
        default: XRCScreenImageSource.Layout(scaling: .fit)
        }
    }

    var conversion: XRCScreenImageSource.Conversion { .drawing }

    /// The picture: drawn white on black (white lit), or the symbol, black on transparent. `card` is the card
    /// the Playing Card example draws; the other examples ignore it.
    func render(card: ScreenPlayingCard = .aceOfSpades) -> ScreenImageInput? {
        switch self {
        case .symbol:
            let configuration = UIImage.SymbolConfiguration(pointSize: 160, weight: .semibold)
            return UIImage(systemName: "sparkles", withConfiguration: configuration).map { .image($0) }
        default:
            return renderPicture(card: card).map { .picture($0) }
        }
    }

    private func renderPicture(card: ScreenPlayingCard) -> CGImage? {
        switch self {
        case .symbol:
            return nil
        case .qrCode:
            return Self.qrCode("XRCKit QR test")
        case .orientation:
            return Self.draw(scale: 1) { context in
                context.fill(CGRect(x: 0, y: 0, width: 6, height: 6))      // top-left: large
                context.fill(CGRect(x: 125, y: 0, width: 3, height: 3))    // top-right: small
                context.fill(CGRect(x: 0, y: 63, width: 1, height: 1))     // bottom-left: one pixel
                context.stroke(CGRect(x: 0.5, y: 0.5, width: 127, height: 63), width: 1)
                context.fillPolygon([CGPoint(x: 64, y: 6), CGPoint(x: 74, y: 20), CGPoint(x: 54, y: 20)])
                context.fill(CGRect(x: 62, y: 20, width: 4, height: 20))
                context.draw("TOP", at: CGPoint(x: 10, y: 15), size: 11, weight: .bold)
                context.draw("BOTTOM", at: CGPoint(x: 72, y: 58), size: 11, weight: .bold)
            }
        case .checkerboard:
            return Self.draw(scale: 1) { context in
                for row in 0..<8 { for column in 0..<16 where (row + column) % 2 == 0 {
                    context.fill(CGRect(x: column * 8, y: row * 8, width: 8, height: 8))
                } }
            }
        case .playingCard:
            return Self.draw(scale: 4) { context in Self.drawCard(card, in: context) }
        default:
            return Self.draw(scale: 4) { context in drawing(in: context) }
        }
    }

    /// A playing card, in screen pixels (128 × 64, y down): a lit card with rounded corners, its index (rank
    /// above a small suit) in the top-left corner and turned upside down in the bottom-right one, and a large
    /// suit in the middle. One drawing for the 52 cards; the ace of spades is the reference for every size
    /// and position.
    private static func drawCard(_ card: ScreenPlayingCard, in context: CGContext) {
        let suit = Suit(card.suit)
        let index = cardIndexOrigin(card.rank)
        func corner() {
            context.draw(card.rank.index, at: index, size: cardIndexSize, weight: .bold, gray: 0)
            suit.fill(in: CGRect(x: 46, y: 16, width: 9, height: 11), context)
        }
        context.fill(CGRect(x: 43, y: 2, width: 42, height: 60), cornerRadius: 4)
        context.setFillColor(gray: 0, alpha: 1)
        corner()
        suit.fill(in: CGRect(x: 53, y: 19, width: 22, height: 26), context)
        context.saveGState()
        context.translateBy(x: 128, y: 64)
        context.rotate(by: .pi)
        corner()
        context.restoreGState()
    }

    private static let cardIndexSize: CGFloat = 12

    /// Where the rank's baseline starts: centred on the ace's "A", but never further left than it, so that a
    /// wide rank such as 10 keeps the ace's margin and grows towards the middle. The ace's own origin is
    /// (46, 14), unchanged.
    private static func cardIndexOrigin(_ rank: ScreenPlayingCard.Rank) -> CGPoint {
        let reference = CGPoint(x: 46, y: 14)
        let ace = CGContext.glyphBounds(ScreenPlayingCard.Rank.ace.index, size: cardIndexSize, weight: .bold)
        let glyphs = CGContext.glyphBounds(rank.index, size: cardIndexSize, weight: .bold)
        let centred = reference.x + ace.midX - glyphs.midX
        return CGPoint(x: max(centred, reference.x + ace.minX - glyphs.minX), y: reference.y)
    }

    /// Vector drawings, in screen pixels (128 × 64, y down).
    private func drawing(in context: CGContext) {
        switch self {
        case .suits:
            for (index, suit) in Suit.allCases.enumerated() {
                suit.fill(in: CGRect(x: 5 + CGFloat(index) * 31, y: 17, width: 25, height: 30), context)
            }
        case .digit:
            context.drawCentered("7", in: CGRect(x: 0, y: 0, width: 128, height: 64), size: 72, weight: .heavy)
        case .espSymbols:
            context.setLineWidth(2.5)
            let size: CGFloat = 20
            for index in 0..<5 {
                let box = CGRect(x: 4 + CGFloat(index) * 25, y: 22, width: size, height: size)
                switch index {
                case 0: context.strokeEllipse(in: box.insetBy(dx: 1.5, dy: 1.5))
                case 1:
                    context.strokeLine(from: CGPoint(x: box.midX, y: box.minY), to: CGPoint(x: box.midX, y: box.maxY))
                    context.strokeLine(from: CGPoint(x: box.minX, y: box.midY), to: CGPoint(x: box.maxX, y: box.midY))
                case 2:
                    for line in 0..<3 {
                        let y = box.minY + 3 + CGFloat(line) * 7
                        context.move(to: CGPoint(x: box.minX, y: y))
                        for step in 1...4 {
                            let x = box.minX + CGFloat(step) * 5
                            context.addQuadCurve(to: CGPoint(x: x, y: y),
                                                 control: CGPoint(x: x - 2.5, y: y + (step % 2 == 0 ? 3 : -3)))
                        }
                        context.strokePath()
                    }
                case 3: context.stroke(box.insetBy(dx: 1.5, dy: 1.5))
                default: context.strokeStar(in: box)
                }
            }
        case .shapes:
            context.fillEllipse(in: CGRect(x: 6, y: 14, width: 36, height: 36))
            context.fillPolygon([CGPoint(x: 64, y: 12), CGPoint(x: 84, y: 50), CGPoint(x: 44, y: 50)])
            context.setLineWidth(3)
            context.stroke(CGRect(x: 89.5, y: 15.5, width: 33, height: 33))
        case .logo:
            context.setLineWidth(3)
            context.addPath(CGPath(roundedRect: CGRect(x: 14, y: 8, width: 100, height: 48), cornerWidth: 10,
                                   cornerHeight: 10, transform: nil))
            context.strokePath()
            context.drawCentered("XRC", in: CGRect(x: 14, y: 8, width: 100, height: 48), size: 30, weight: .black)
        default:
            break
        }
    }

    // MARK: Drawing

    /// A white-on-black picture of the screen's size times `scale`, drawn in screen pixels with y down.
    private static func draw(scale: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let context = CGContext(data: nil, width: 128 * scale, height: 64 * scale, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 128 * scale, height: 64 * scale))
        context.translateBy(x: 0, y: CGFloat(64 * scale))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.setFillColor(gray: 1, alpha: 1)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setShouldAntialias(scale > 1)
        body(context)
        return context.makeImage()
    }

    /// A QR code at 2 screen pixels per module, dark modules on a lit screen (the polarity readers expect).
    private static func qrCode(_ message: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(message.utf8), forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage,
              let modules = CIContext(options: [.useSoftwareRenderer: false]).createCGImage(output, from: output.extent),
              let grid = moduleGrid(modules) else { return nil }
        let count = grid.count
        let scale = max(1, min(64 / (count + 8), 128 / (count + 8)))
        let side = count * scale
        let origin = CGPoint(x: (128 - side) / 2, y: (64 - side) / 2)
        return draw(scale: 1) { context in
            context.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
            context.setFillColor(gray: 0, alpha: 1)
            for (row, line) in grid.enumerated() {
                for (column, isDark) in line.enumerated() where isDark {
                    context.fill(CGRect(x: Int(origin.x) + column * scale, y: Int(origin.y) + row * scale,
                                        width: scale, height: scale))
                }
            }
        }
    }

    /// The QR code's modules, without the margin Core Image adds.
    private static func moduleGrid(_ image: CGImage) -> [[Bool]]? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let dark = (0..<height).map { y in (0..<width).map { x in pixels[y * width + x] < 128 } }
        guard let top = dark.firstIndex(where: { $0.contains(true) }),
              let bottom = dark.lastIndex(where: { $0.contains(true) }),
              let left = (0..<width).first(where: { x in dark.contains { $0[x] } }),
              let right = (0..<width).last(where: { x in dark.contains { $0[x] } }) else { return nil }
        return dark[top...bottom].map { Array($0[left...right]) }
    }
}

/// What a picture is made from: a bitmap, a UIKit image (a symbol), or the data of a photo.
enum ScreenImageInput {
    case picture(CGImage)
    case image(UIImage)
    case data(Data)
}

/// Card suits as filled paths in a box, y down. Original shapes built from circles and triangles.
private enum Suit: CaseIterable {
    case spades, hearts, diamonds, clubs

    init(_ suit: XRCCardSuit) {
        switch suit {
        case .spades: self = .spades
        case .hearts: self = .hearts
        case .diamonds: self = .diamonds
        case .clubs: self = .clubs
        }
    }

    func fill(in box: CGRect, _ context: CGContext) {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: box.minX + x * box.width, y: box.minY + y * box.height)
        }
        // Each shape is filled on its own: overlapping shapes of opposite directions would cancel out.
        func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            let r = radius * box.width
            context.fillEllipse(in: CGRect(x: point(x, y).x - r, y: point(x, y).y - r, width: 2 * r, height: 2 * r))
        }
        func polygon(_ points: [(CGFloat, CGFloat)]) {
            context.addLines(between: points.map { point($0.0, $0.1) })
            context.closePath()
            context.fillPath()
        }
        switch self {
        case .hearts:
            circle(0.27, 0.3, 0.26)
            circle(0.73, 0.3, 0.26)
            polygon([(0.02, 0.38), (0.98, 0.38), (0.5, 0.95)])
        case .diamonds:
            polygon([(0.5, 0), (0.88, 0.5), (0.5, 1), (0.12, 0.5)])
        case .spades:
            circle(0.27, 0.58, 0.24)
            circle(0.73, 0.58, 0.24)
            polygon([(0.5, 0.02), (0.04, 0.55), (0.96, 0.55)])
            polygon([(0.5, 0.6), (0.32, 1), (0.68, 1)])
        case .clubs:
            circle(0.5, 0.24, 0.22)
            circle(0.25, 0.56, 0.22)
            circle(0.75, 0.56, 0.22)
            circle(0.5, 0.5, 0.14)
            polygon([(0.5, 0.5), (0.32, 1), (0.68, 1)])
        }
    }
}

private extension CGContext {
    func fill(_ rect: CGRect, cornerRadius: CGFloat) {
        addPath(CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
        fillPath()
    }

    func fillPolygon(_ points: [CGPoint]) {
        addLines(between: points)
        closePath()
        fillPath()
    }

    func strokeLine(from start: CGPoint, to end: CGPoint) {
        strokeLineSegments(between: [start, end])
    }

    func strokeStar(in box: CGRect) {
        let center = CGPoint(x: box.midX, y: box.midY + 1)
        let points = (0..<10).map { index -> CGPoint in
            let radius = index % 2 == 0 ? box.width / 2 : box.width / 5
            let angle = -CGFloat.pi / 2 + CGFloat(index) * .pi / 5
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        addLines(between: points)
        closePath()
        strokePath()
    }

    /// Text in `gray`, with its baseline at `point` (y down).
    func draw(_ string: String, at point: CGPoint, size: CGFloat, weight: UIFont.Weight, gray: CGFloat = 1) {
        let line = Self.line(string, size: size, weight: weight, gray: gray)
        saveGState()
        textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        textPosition = point
        CTLineDraw(line, self)
        restoreGState()
    }

    /// Text centered on its glyphs' bounds.
    func drawCentered(_ string: String, in rect: CGRect, size: CGFloat, weight: UIFont.Weight) {
        let line = Self.line(string, size: size, weight: weight, gray: 1)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        draw(string, at: CGPoint(x: rect.midX - bounds.midX, y: rect.midY + bounds.midY), size: size, weight: weight)
    }

    /// The bounds of the glyphs of `string`, relative to its baseline origin (y up).
    static func glyphBounds(_ string: String, size: CGFloat, weight: UIFont.Weight) -> CGRect {
        CTLineGetBoundsWithOptions(line(string, size: size, weight: weight, gray: 1), .useGlyphPathBounds)
    }

    private static func line(_ string: String, size: CGFloat, weight: UIFont.Weight, gray: CGFloat) -> CTLine {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: CGColor(gray: gray, alpha: 1)]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }
}
#endif
