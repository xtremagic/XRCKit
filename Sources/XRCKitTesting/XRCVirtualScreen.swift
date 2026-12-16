import Foundation
import Observation
import XRCKit

/// The 128 × 64 monochrome screen of a virtual remote, as its firmware draws it.
///
/// Images are known pixel for pixel: they are the bytes XRCKit sent, assembled the way firmware 2.1.x
/// assembles them. Texts are known as text only: the firmware draws them with its own font, which the
/// simulator doesn't reproduce, so a text has no exact pixels here.
@MainActor
@Observable
public final class XRCVirtualScreen {
    /// What the screen shows.
    public enum Content: Hashable, Sendable {
        /// Nothing lit.
        case blank
        /// A text, card suits written `{S}` `{H}` `{D}` `{C}` as the remote receives them.
        case text(String)
        /// An image, exactly.
        case image(XRCScreenImage)

        /// The text with its suits as symbols (♠ ♥ ♦ ♣), for display; `nil` for anything but a text.
        public var readableText: String? {
            guard case .text(let raw) = self else { return nil }
            var text = raw
            for (code, symbol) in [("{S}", "♠"), ("{H}", "♥"), ("{D}", "♦"), ("{C}", "♣"),
                                   ("{s}", "♠"), ("{h}", "♥"), ("{d}", "♦"), ("{c}", "♣")] {
                text = text.replacingOccurrences(of: code, with: symbol)
            }
            return text
        }

        /// The exact pixels: known for images and for a blank screen, unknown for texts.
        public var pixels: XRCScreenImage? {
            switch self {
            case .blank: .blank
            case .image(let image): image
            case .text: nil
            }
        }
    }

    /// The current content.
    public private(set) var content: Content = .blank
    /// Every content drawn since the remote started, oldest first (at most 100).
    public private(set) var history: [Content] = []
    /// The content before the current one.
    public var previousContent: Content? { history.dropLast().last }
    /// The bytes of an image received so far: between 1 and 1023 while an image arrives or after one was
    /// stopped midway, 0 otherwise. Firmware 2.1.x keeps them until a reset, a disconnection or a
    /// restart, and appends the next image to them.
    public private(set) var receivedImageByteCount = 0
    /// Texts and images received but not drawn yet (firmware 2.1.x draws after a vibration ends).
    public internal(set) var pendingDrawCount = 0

    /// Every write to the image characteristic, in order (reset writes are empty).
    package private(set) var imageWrites: [Data] = []
    /// The complete images queued for drawing, in order.
    package private(set) var completedImages: [Data] = []
    /// Every write to the text characteristic, in order.
    package private(set) var textWrites: [Data] = []

    @ObservationIgnored private var buffer = [UInt8](repeating: 0, count: 1024)
    /// The copy of the last complete image the firmware draws from.
    @ObservationIgnored private var latestImage: XRCScreenImage?

    init() {}

    // MARK: Firmware behavior

    /// A Screen Text write: copied into a 50-byte buffer; the remote clears the screen and
    /// draws it. Returns what it draws.
    func receivedText(_ data: Data) -> Content {
        record(data, in: &textWrites)
        let raw = String(decoding: data.prefix(50).prefix { $0 != 0 }, as: UTF8.self)
        return raw.allSatisfy({ $0 == " " }) || raw.isEmpty ? .blank : .text(raw)
    }

    /// A Screen Image write: appended at an offset; an empty
    /// write resets the offset; a write that would overflow is dropped and resets it; a full buffer is
    /// queued for drawing and the offset starts over. Returns whether an image is complete.
    func receivedImageBytes(_ data: Data) -> Bool {
        record(data, in: &imageWrites)
        if data.isEmpty {
            receivedImageByteCount = 0
        } else if receivedImageByteCount + data.count <= buffer.count {
            for (index, byte) in data.enumerated() { buffer[receivedImageByteCount + index] = byte }
            receivedImageByteCount += data.count
            if receivedImageByteCount == buffer.count {
                receivedImageByteCount = 0
                record(Data(buffer), in: &completedImages)
                // Copied into the one buffer queued messages point to: an image
                // completed before an earlier one is drawn replaces it there.
                latestImage = try? XRCScreenImage(bitmap: Data(buffer))
                return latestImage != nil
            }
        } else {
            receivedImageByteCount = 0
        }
        return false
    }

    /// The connection ended: the reception offset restarts.
    func connectionEnded() {
        receivedImageByteCount = 0
    }

    /// The remote restarted or was turned off: nothing is shown, nothing is kept.
    func powerCycled() {
        receivedImageByteCount = 0
        latestImage = nil
        if content != .blank { draw(.blank) }
    }

    /// Draws the last complete image, as a queued image message does.
    func drawLatestImage() {
        if let latestImage { draw(.image(latestImage)) }
    }

    func draw(_ new: Content) {
        content = new
        history.append(new)
        if history.count > 100 { history.removeFirst(history.count - 100) }
    }

    /// Forgets the earlier contents and the recorded writes. The screen's state stays: its content (the
    /// only entry left in ``history``), the image bytes received so far, the drawings waiting and the last
    /// complete image.
    func clearHistory() {
        history = history.last.map { [$0] } ?? []
        imageWrites = []
        completedImages = []
        textWrites = []
    }

    /// Keeps the last 1000 writes: a long session with live updates doesn't grow without limit.
    private func record(_ data: Data, in list: inout [Data]) {
        list.append(data)
        if list.count > 1000 { list.removeFirst(list.count - 1000) }
    }
}
