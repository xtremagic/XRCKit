import Foundation
import Observation

/// The remote's screen: texts, images, and what XRCKit last had accepted.
///
/// Use it through ``XRCRemote/screen``:
///
/// ```swift
/// try await remote.screen.show(XRCScreenText("A♠"))
/// try await remote.screen.show(image)          // an XRCScreenImage
/// try await remote.screen.clear()
/// ```
///
/// One thing is written to the screen at a time, in the order requested, at least 200 ms apart, and not while
/// a haptic playback requested through XRCKit is in progress (firmware 2.1.x draws nothing while it
/// vibrates). A request still waiting for its turn when a newer one arrives is replaced: its call throws
/// ``XRCError/superseded``. An image is sent in several Bluetooth writes (``transfer``); a request that
/// arrives meanwhile waits for the transfer to end, so the screen shows what was requested last.
///
/// The remote never reports what its screen shows. A call returns once the remote has acknowledged every
/// byte: the content is then ``lastContent``, which says what XRCKit sent, not what the screen displays.
/// See <doc:UsingScreenImages> and <doc:UsingTheScreen>.
@MainActor
@Observable
public final class XRCScreen {
    /// The text or image the remote last acknowledged on this connection; `nil` before the first one, after a
    /// disconnection, and after another operation wrote to the screen.
    public internal(set) var lastContent: XRCScreenContent?
    /// The content waiting for its turn, if any.
    public internal(set) var pending: XRCScreenContent?
    /// The image being sent, from its first write to its last acknowledgement; `nil` otherwise.
    public internal(set) var transfer: XRCScreenImageTransfer?

    @ObservationIgnored weak var remote: XRCRemote?

    init() {}

    /// True if the selected remote can show images (``XRCFeature/screenImage``), from its latest connection.
    public var supportsImages: Bool { remote?.device?.capabilities.supports(.screenImage) == true }

    /// True if the selected remote can show texts (``XRCFeature/screenText``), from its latest connection.
    public var supportsText: Bool { remote?.device?.capabilities.supports(.screenText) == true }

    /// Shows an image in place of what the screen showed.
    ///
    /// Returns once the remote has acknowledged the whole image. Its 1024 bytes are sent in several
    /// writes; ``transfer`` follows the progress.
    /// - Throws: ``XRCError/superseded`` if a newer request replaced this one while it waited;
    ///   ``XRCError/cancelled`` if the calling task is cancelled before the last write (the remote then keeps
    ///   showing what it showed); ``XRCError/notConnected`` if the connection ends first;
    ///   ``XRCError/unsupported(_:)`` for a remote without images (``XRCFeature/screenImage``);
    ///   ``XRCError/busy`` while the remote is reserved for another operation or if it refuses a write;
    ///   ``XRCError/timedOut``, ``XRCError/communicationFailed(_:)``, ``XRCError/noSelection``,
    ///   ``XRCError/bluetoothUnavailable(_:)`` or ``XRCError/incompatibleFirmware``.
    public func show(_ image: XRCScreenImage) async throws(XRCError) {
        guard let remote else { throw .notConnected }
        try await remote.showOnScreen(.image(image))
    }

    /// Shows a text in place of what the screen showed; the same as ``XRCRemote/showText(_:)``.
    /// - Throws: like ``show(_:)-(XRCScreenImage)``, with ``XRCFeature/screenText``.
    public func show(_ text: XRCScreenText) async throws(XRCError) {
        guard let remote else { throw .notConnected }
        try await remote.showOnScreen(.text(text))
    }

    /// Clears the screen, whatever it shows: the same as ``XRCRemote/clearScreen()``.
    /// - Throws: like ``show(_:)-(XRCScreenText)``.
    public func clear() async throws(XRCError) {
        try await show(XRCScreenText.blank)
    }
}

/// What XRCKit asked the screen to show.
@nonexhaustive
public enum XRCScreenContent: Hashable, Sendable {
    case text(XRCScreenText)
    case image(XRCScreenImage)
}

/// An image being sent to the remote.
///
/// The image's 1024 bytes are sent in order, one acknowledged write at a time, after a reset of the
/// remote's reception buffer when a previous image to this remote was stopped midway. Acknowledged bytes
/// are bytes the remote has received into its buffer; the remote draws the image once it has all of
/// them, and never reports that it did.
public struct XRCScreenImageTransfer: Identifiable, Hashable, Sendable {
    public let id: UUID
    /// The image being sent.
    public let image: XRCScreenImage
    /// The image bytes the remote has acknowledged so far, from 0 to ``XRCScreenImage/byteCount``.
    public internal(set) var acknowledgedByteCount: Int
    /// The most bytes in one write, as Bluetooth allows on this connection.
    public let packetLength: Int
    /// The writes the transfer takes, the reset included.
    public let writeCount: Int
    /// When the first write was sent.
    public let startedAt: ContinuousClock.Instant

    /// The share of the image acknowledged, from 0 to 1.
    public var progress: Double { Double(acknowledgedByteCount) / Double(XRCScreenImage.byteCount) }
}
