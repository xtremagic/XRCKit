import Foundation

// Maintenance channel for the official maintenance app.
//
// These declarations are SPI: they are visible only to code that imports XRCKit with
// `@_spi(XRCMaintenance) import XRCKit`. They aren't part of XRCKit's public API, aren't covered by
// semantic versioning and aren't documented for app developers. XRCKit is open source: anyone can use
// this channel, and nothing relies on it being hidden. The safety of maintenance operations (firmware
// updates in particular) is the firmware's responsibility, never this SPI's.

extension XRCRemote {
    /// Opens raw access to the connected remote, for maintenance.
    ///
    /// While the session is open, public commands throw ``XRCError/busy``; events keep being delivered.
    /// The session ends with ``XRCMaintenanceSession/end()``, when it is released, or when the
    /// connection ends; it never survives a reconnection.
    /// - Throws: ``XRCError/noSelection``, ``XRCError/notConnected``, or ``XRCError/busy`` if a session is
    ///   already open.
    @_spi(XRCMaintenance)
    public func beginMaintenanceSession() async throws(XRCError) -> XRCMaintenanceSession {
        guard selection != nil else { throw .noSelection }
        guard link?.isReady == true else { throw .notConnected }
        if maintenance?.isOpen == true { throw .busy }
        // Let the previous session turn its notifications off first, or they would go off under this one.
        await maintenanceTeardown?.value
        guard let link, link.isReady else { throw .notConnected }
        if maintenance?.isOpen == true { throw .busy }
        let session = XRCMaintenanceSession(remote: self, epoch: link.epoch)
        maintenance = session
        return session
    }
}

/// Raw access to the connected remote's Bluetooth characteristics, for maintenance.
///
/// Characteristics are identified by their UUID, whatever their service. Every write expects a response.
///
/// One rule applies here as everywhere in XRCKit: haptic writes are checked before they are sent. A Haptic
/// Sequence takes 8 bytes, without effect 118 or 124–127; Play Haptic is written only after this session
/// wrote a checked sequence, never to replay what another app left on the remote; a Free Haptic write takes 1
/// to 50 steps, without the end byte, and strength 0 only on a remote with silent pauses.
@_spi(XRCMaintenance)
@MainActor
public final class XRCMaintenanceSession {
    /// False once the session has ended, or its remote was released; every call then throws
    /// ``XRCError/notConnected``.
    public var isOpen: Bool { open && remote != nil }
    private var open = true

    private weak var remote: XRCRemote?
    private let epoch: Int
    private var streams: [UUID: [UUID: AsyncStream<Data>.Continuation]] = [:]
    /// Notifications this session turned on, turned off again when it ends while still connected.
    private var enabled: Set<UUID> = []
    /// This session wrote a checked Haptic Sequence.
    private var wroteCheckedSequence = false
    private var lastSequence: Data?

    init(remote: XRCRemote, epoch: Int) {
        self.remote = remote
        self.epoch = epoch
    }

    isolated deinit {
        end()
    }

    /// True if the connected remote has this characteristic.
    public func contains(_ characteristic: UUID) -> Bool {
        guard let (_, _, attributes) = try? current() else { return false }
        return attributes.contains(characteristic)
    }

    public func read(_ characteristic: UUID) async throws(XRCError) -> Data {
        let (remote, id, _) = try current(requiring: characteristic)
        let value = try await remote.backend.central.read(characteristic, on: id)
        _ = try current()
        return value
    }

    public func write(_ data: Data, to characteristic: UUID) async throws(XRCError) {
        let (remote, id, _) = try current(requiring: characteristic)
        if characteristic == GATT.hapticSequence {
            try HapticSequenceCodec.check(data)
        }
        if characteristic == GATT.freeHaptic {
            try FreeHapticCodec.check(data, allowsSilentSteps: remote.link?.capabilities.supports(.vibrationPauses) == true)
        }
        if characteristic == GATT.playHaptic, data.first == 0x01, !wroteCheckedSequence {
            throw .invalidArgument("write a haptic sequence in this session before playing it")
        }
        if characteristic == GATT.screenImage {
            remote.screenImageBufferDirty.insert(id)
            remote.screenImageBufferEmpty.remove(id)
            remote.maintenanceImageWrites += 1
        }
        if characteristic == GATT.screenText || characteristic == GATT.screenImage {
            remote.screenWrites += 1
            remote.lastScreenText = nil
        }
        try await remote.backend.central.write(data, to: characteristic, on: id)
        if characteristic == GATT.hapticSequence {
            wroteCheckedSequence = true
            lastSequence = data
        }
        if characteristic == GATT.freeHaptic || (characteristic == GATT.playHaptic && data.first == 0x01) {
            remote.haptics.maintenanceVibrationSent(data, to: characteristic, sequence: lastSequence)
        }
    }

    /// Notifications of a characteristic, until the stream is cancelled or the session ends.
    public func notifications(from characteristic: UUID) async throws(XRCError) -> AsyncStream<Data> {
        let (remote, id, _) = try current(requiring: characteristic)
        try await remote.backend.central.setNotifications(true, for: characteristic, on: id)
        // The session may have ended while subscribing.
        _ = try current()
        enabled.insert(characteristic)
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let token = UUID()
        streams[characteristic, default: [:]][token] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.streams[characteristic]?[token] = nil }
        }
        return stream
    }

    /// Ends the session. Public commands are accepted again. Notifications the session turned on are turned
    /// off; a session released without calling `end()` does the same.
    public func end() {
        guard open else { return }
        if let remote, let link = remote.link, link.epoch == epoch {
            let central = remote.backend.central
            let id = link.id
            let toDisable = enabled.subtracting(remote.engineAttributes)
            if !toDisable.isEmpty {
                let previous = remote.maintenanceTeardown
                remote.maintenanceTeardown = Task { @MainActor in
                    await previous?.value
                    for attribute in toDisable { try? await central.setNotifications(false, for: attribute, on: id) }
                }
            }
        }
        close()
    }

    // MARK: Engine side

    /// Whether the open session turned on the notifications of `attribute`.
    func uses(_ attribute: UUID) -> Bool { isOpen && enabled.contains(attribute) }

    /// Called by the remote for every notification of the connection.
    func deliver(_ value: Data, from attribute: UUID) {
        guard isOpen, let targets = streams[attribute] else { return }
        for continuation in targets.values { continuation.yield(value) }
    }

    /// Ends the session without touching the remote (the connection is gone or going).
    func close() {
        guard open else { return }
        open = false
        let all = streams.values.flatMap(\.values)
        streams = [:]
        for continuation in all { continuation.finish() }
    }

    private func current(requiring characteristic: UUID? = nil) throws(XRCError) -> (XRCRemote, UUID, Set<UUID>) {
        guard isOpen, let remote, let link = remote.link, link.epoch == epoch, link.isReady else {
            close()
            throw .notConnected
        }
        if let characteristic, !link.attributes.contains(characteristic) {
            throw .communicationFailed("characteristic not found")
        }
        return (remote, link.id, link.attributes)
    }
}
