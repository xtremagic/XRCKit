import Foundation

// Extension point for packages that add features on top of XRCKit.
//
// These declarations are SPI: they are visible only to code that imports XRCKit with
// `@_spi(XRCExtensions) import XRCKit`. They aren't part of XRCKit's public API, aren't covered by
// semantic versioning and aren't documented for app developers. SPI is a visibility tool, not a security
// boundary.

/// Identifies a Bluetooth attribute (characteristic) of the remote.
@_spi(XRCExtensions)
public struct XRCAttributeID: Hashable, Sendable {
    public let uuid: UUID
    public init(_ uuid: UUID) { self.uuid = uuid }
}

/// Access given to an extension while the selected remote is connected.
///
/// A link is valid for one connection only. After ``XRCRemoteExtension/linkDidClose()`` every call
/// throws ``XRCError/notConnected`` and registered handlers are no longer called.
@_spi(XRCExtensions)
@MainActor
public protocol XRCExtensionLink: AnyObject {
    /// True if the connected remote has this attribute.
    func contains(_ attribute: XRCAttributeID) -> Bool
    func read(_ attribute: XRCAttributeID) async throws(XRCError) -> Data
    func write(_ data: Data, to attribute: XRCAttributeID) async throws(XRCError)
    /// Subscribes to notifications of an attribute for the lifetime of this link.
    func notifications(from attribute: XRCAttributeID, _ handler: @escaping @MainActor (Data) -> Void) async throws(XRCError)
    /// Reports the button state decoded by the extension. XRCKit emits ``XRCEvent/buttonPressed`` or
    /// ``XRCEvent/buttonReleased`` only when the state changes, with the same rules as for its own events.
    /// Ignored if the remote reports the button through the public protocol.
    func reportButtonState(_ isPressed: Bool)
}

/// An object installed on an ``XRCRemote`` that is told when a connection opens and closes.
@_spi(XRCExtensions)
@MainActor
public protocol XRCRemoteExtension: AnyObject {
    /// Called once the selected remote is connected and XRCKit has read its state.
    func prepare(_ link: any XRCExtensionLink)
    /// Called when the connection ends.
    func linkDidClose()
    /// True if the extension provides the features of firmware older than the public protocol. When an
    /// installed extension returns true, ``XRCRemote/isFirmwareUpdateRequired`` stays false for such
    /// firmware; the public commands still throw ``XRCError/firmwareUpdateRequired``.
    var handlesLegacyFirmware: Bool { get }
}

extension XRCRemote {
    /// Installs an extension. One instance per type; installing the same type again replaces it.
    /// If a connection is ready, the extension is prepared at once.
    @_spi(XRCExtensions)
    public func install<E: XRCRemoteExtension>(_ item: E) {
        let key = ObjectIdentifier(E.self)
        if let replaced = extensions[key], let replacedLink = extensionLinks.removeValue(forKey: key) {
            // The replaced instance loses its link and its notification handlers.
            replacedLink.close()
            replaced.linkDidClose()
        }
        let box = ExtensionBox(item)
        extensions[key] = box
        if let link, link.isReady {
            isFirmwareUpdateRequiredAfterInstall()
            prepareExtension(key, box, epoch: link.epoch)
        }
    }

    /// The installed extension of this type, if any.
    @_spi(XRCExtensions)
    public func installedExtension<E: XRCRemoteExtension>(_ type: E.Type) -> E? {
        (extensions[ObjectIdentifier(E.self)] as? ExtensionBox<E>)?.item
    }
}

/// Type-erased extension, internal.
@MainActor
protocol AnyRemoteExtension {
    func prepare(_ link: any XRCExtensionLink)
    func linkDidClose()
    var handlesLegacyFirmware: Bool { get }
}

@MainActor
struct ExtensionBox<E: XRCRemoteExtension>: AnyRemoteExtension {
    let item: E
    init(_ item: E) { self.item = item }
    func prepare(_ link: any XRCExtensionLink) { item.prepare(link) }
    func linkDidClose() { item.linkDidClose() }
    var handlesLegacyFirmware: Bool { item.handlesLegacyFirmware }
}

/// The link given to extensions. Holds the remote weakly and the epoch of its connection.
@MainActor
final class ExtensionLink: XRCExtensionLink {
    private weak var remote: XRCRemote?
    private let epoch: Int
    private var isClosed = false

    func close() { isClosed = true }

    init(remote: XRCRemote, epoch: Int) {
        self.remote = remote
        self.epoch = epoch
    }

    private func current() throws(XRCError) -> (XRCRemote, UUID, Set<UUID>) {
        guard !isClosed, let remote, let link = remote.link, link.epoch == epoch, link.isReady else { throw .notConnected }
        return (remote, link.id, link.attributes)
    }

    func contains(_ attribute: XRCAttributeID) -> Bool {
        guard let (_, _, attributes) = try? current() else { return false }
        return attributes.contains(attribute.uuid)
    }

    func read(_ attribute: XRCAttributeID) async throws(XRCError) -> Data {
        let (remote, id, attributes) = try current()
        guard attributes.contains(attribute.uuid) else { throw .firmwareUpdateRequired }
        return try await remote.backend.central.read(attribute.uuid, on: id)
    }

    func write(_ data: Data, to attribute: XRCAttributeID) async throws(XRCError) {
        let (remote, id, attributes) = try current()
        guard attributes.contains(attribute.uuid) else { throw .firmwareUpdateRequired }
        try await remote.backend.central.write(data, to: attribute.uuid, on: id)
    }

    func notifications(from attribute: XRCAttributeID, _ handler: @escaping @MainActor (Data) -> Void) async throws(XRCError) {
        let (remote, id, attributes) = try current()
        guard attributes.contains(attribute.uuid) else { throw .firmwareUpdateRequired }
        try await remote.backend.central.setNotifications(true, for: attribute.uuid, on: id)
        // The connection may have ended while subscribing.
        guard !isClosed, remote.link?.epoch == epoch else { throw .notConnected }
        remote.extensionHandlers[attribute.uuid, default: []].append { [weak self] data in
            guard let self, !self.isClosed else { return }
            handler(data)
        }
    }

    func reportButtonState(_ isPressed: Bool) {
        guard let (remote, _, _) = try? current(), remote.link?.isModern == false else { return }
        // The notification time when called from a handler; the current time otherwise.
        remote.applyButton(isPressed, receivedAt: remote.dispatchTime ?? .now)
    }
}

extension XRCRemote {
    func isFirmwareUpdateRequiredAfterInstall() {
        guard let link, link.isReady else { return }
        setFirmwareUpdateRequired(!link.isModern && !extensions.values.contains { $0.handlesLegacyFirmware })
    }
}
