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
    /// Opening doesn't wait for the remote's other work: operations in progress stop at their next step
    /// (see ``XRCMaintenanceSession`` for what is allowed during a session). One exception: a haptic write
    /// already sent through this `XRCRemote` (a vibration, a pattern, a pulse of `identify()`) can't be withdrawn, so opening waits for
    /// the remote's answer, at most Core Bluetooth's operation timeout (10 seconds). Public commands are
    /// refused from the start of that wait, and a playback the remote accepted is in `haptics.current` when
    /// the session is returned: check `haptics.isPlaying` then, not only before opening. The session ends with
    /// ``XRCMaintenanceSession/end()``, when it is released, or when the connection ends; it never survives
    /// a reconnection.
    /// - Throws: ``XRCError/noSelection``, ``XRCError/notConnected``, ``XRCError/cancelled`` if the calling
    ///   task is cancelled, or ``XRCError/busy`` if a session is already open on this remote, through this
    ///   `XRCRemote` or another one of the process.
    @_spi(XRCMaintenance)
    public func beginMaintenanceSession() async throws(XRCError) -> XRCMaintenanceSession {
        guard selection != nil else { throw .noSelection }
        guard link?.isReady == true else { throw .notConnected }
        if isInMaintenance { throw .busy }
        // Let the previous session turn its notifications off first, or they would go off under this one.
        await maintenanceTeardown?.value
        if Task.isCancelled { throw .cancelled }
        guard let link, link.isReady else { throw .notConnected }
        if isInMaintenance { throw .busy }
        let session = XRCMaintenanceSession(remote: self, epoch: link.epoch, peripheral: link.id)
        maintenance = session
        if haptics.isSending {
            // Open already: nothing new is sent meanwhile, and a pattern's next write is refused.
            await haptics.waitUntilSent()
            if Task.isCancelled {
                session.end()
                throw .cancelled
            }
            // The connection ended meanwhile.
            guard session.isOpen else { throw .notConnected }
        }
        return session
    }
}

/// Raw access to the connected remote's Bluetooth characteristics, for maintenance.
///
/// Characteristics are identified by their UUID, whatever their service. Every write expects a response.
/// The channel is generic: it knows no maintenance protocol, and it isn't a security boundary (anyone can
/// import the SPI; what a remote accepts is the firmware's decision).
///
/// **One session at a time per remote.** Opening a second session on the same remote, through the same
/// `XRCRemote` or another one of the process, throws ``XRCError/busy``. Sessions on different remotes are
/// independent.
///
/// **While a session is open:**
/// - Delivered as usual: events (button, magnet, taps and double taps, with their arbitration), motion
///   streams already running, the end of a haptic playback already started, connection state and device
///   information.
/// - Waiting until the session ends: a motion stream started during it (its sensor's state is
///   ``XRCSensorState/waiting``): nothing new is turned on under the session. A sensor whose notifications
///   the session itself turned on is shared at once.
/// - Refused with ``XRCError/busy``: vibrations and haptic patterns, `identify()`, screen texts, images and
///   clearing, including requests that were waiting for their turn; another session.
/// - Stopped at their next step with ``XRCError/busy``: an image transfer (the remote's buffer is then known
///   to be incomplete, and the next image starts with a reset) and the pulses of `identify()`. If clearing the
///   name `identify()` showed falls during the session, it is skipped: the name stays until the next screen
///   write.
/// - Nothing is suspended or resumed behind the caller's back: a motion stream keeps its notifications on;
///   stop it first if the session needs the bandwidth.
/// - `disconnect()`, `forget()` and a new selection are accepted, and end the session.
///
/// **Ending.** The session ends with ``end()``, when its owner releases it, when its `XRCRemote` is released,
/// and when the connection ends for any reason: a disconnection, a remote out of range or restarting,
/// Bluetooth turned off, or an operation without an answer (Core Bluetooth's 10-second timeout closes the
/// connection). It never resumes after a reconnection. Once it has ended, its notification streams finish,
/// every call throws ``XRCError/notConnected``, public commands are accepted again at once, and the
/// notifications it turned on are turned off if the connection is still up (a new session waits for that).
///
/// **Time limits and cancellation.** Every read, write or subscription completes, fails or times out within
/// Core Bluetooth's operation timeout (10 seconds); a timeout closes the connection, so nothing stays
/// pending. A call from a cancelled task throws ``XRCError/cancelled`` and sends nothing. An operation
/// already sent can't be withdrawn: it completes with the remote's answer, a timeout or a disconnection. A
/// write the remote acknowledged is reported as done even if the session ended meanwhile; a read then throws
/// ``XRCError/notConnected``.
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
    /// The remote's Bluetooth identifier, for the one-session-per-remote rule.
    private let peripheral: UUID
    private var streams: [UUID: [UUID: AsyncStream<Data>.Continuation]] = [:]
    /// Notifications this session turned on, turned off again when it ends while still connected.
    private var enabled: Set<UUID> = []
    /// This session wrote a checked Haptic Sequence.
    private var wroteCheckedSequence = false
    private var lastSequence: Data?

    /// The open session of each remote in the process, held weakly.
    private static var sessions: [UUID: WeakSession] = [:]

    private struct WeakSession {
        weak var session: XRCMaintenanceSession?
    }

    /// The motion of other `XRCRemote` objects of the process whose streams wait for the end of the session
    /// open on a remote, by remote, held weakly: the session's own `XRCRemote` is told directly.
    private static var waitingMotions: [UUID: [WeakMotion]] = [:]

    private struct WeakMotion {
        weak var motion: XRCMotion?
    }

    /// `motion`, of an `XRCRemote` connected to `peripheral` that doesn't own its session, has a stream
    /// waiting for that session to end: it is reconciled once the session has ended and turned off its
    /// notifications.
    static func reconcileAtEnd(of peripheral: UUID, _ motion: XRCMotion) {
        var waiting = waitingMotions[peripheral, default: []].filter { $0.motion != nil }
        if !waiting.contains(where: { $0.motion === motion }) { waiting.append(WeakMotion(motion: motion)) }
        waitingMotions[peripheral] = waiting
    }

    /// Motions still registered for `peripheral` (resource tests).
    static func waitingMotionCount(on peripheral: UUID) -> Int {
        waitingMotions[peripheral]?.filter { $0.motion != nil }.count ?? 0
    }

    /// Whether the one-session-per-remote registry still has an entry for `peripheral` (resource tests;
    /// the registry is shared by the tests running in parallel, each with its own remotes).
    static func isRegistered(_ peripheral: UUID) -> Bool { sessions[peripheral] != nil }

    /// Notification streams still open (resource tests).
    var streamCount: Int { streams.values.reduce(0) { $0 + $1.count } }

    /// Whether a session of any `XRCRemote` of the process is open on the remote `peripheral`.
    static func isOpen(on peripheral: UUID) -> Bool {
        sessions[peripheral]?.session?.isOpen == true
    }

    init(remote: XRCRemote, epoch: Int, peripheral: UUID) {
        self.remote = remote
        self.epoch = epoch
        self.peripheral = peripheral
        Self.sessions[peripheral] = WeakSession(session: self)
    }

    isolated deinit {
        end()
    }

    /// True if the connected remote has this characteristic.
    public func contains(_ characteristic: UUID) -> Bool {
        guard let (_, _, attributes) = try? current() else { return false }
        return attributes.contains(characteristic)
    }

    /// The longest value one write can carry on this connection: the connection's single-packet length
    /// (ATT MTU − 3), from 20 to 512 bytes. Writing longer values isn't refused, but needs more than one
    /// Bluetooth exchange.
    public func maximumWriteLength() throws(XRCError) -> Int {
        let (remote, id, _) = try current()
        return min(max(remote.backend.central.maximumWriteLength(on: id), 20), 512)
    }

    public func read(_ characteristic: UUID) async throws(XRCError) -> Data {
        let (remote, id, _) = try current(requiring: characteristic)
        if Task.isCancelled { throw .cancelled }
        let value = try await remote.backend.central.read(characteristic, on: id)
        _ = try current()
        return value
    }

    public func write(_ data: Data, to characteristic: UUID) async throws(XRCError) {
        let (remote, id, _) = try current(requiring: characteristic)
        if Task.isCancelled { throw .cancelled }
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
        if Task.isCancelled { throw .cancelled }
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
        // In deinit, weak references to this session already read nil.
        if let other = Self.sessions[peripheral]?.session, other !== self {} else { Self.sessions[peripheral] = nil }
        let all = streams.values.flatMap(\.values)
        streams = [:]
        for continuation in all { continuation.finish() }
        // Motion streams started during the session waited for its end (after `end()` set up its teardown,
        // which they await before subscribing).
        if let remote, let link = remote.link, link.epoch == epoch, link.isReady {
            remote.motion.maintenanceEnded()
        }
        // Streams of other `XRCRemote` objects connected to the same remote waited too. They are reconciled
        // after this session's teardown (set up by `end()`), which may turn off a sensor they share at the
        // remote; each checks its own connection, and waits again if another session opened meanwhile.
        if let waiting = Self.waitingMotions.removeValue(forKey: peripheral), !waiting.isEmpty {
            let teardown = remote?.maintenanceTeardown
            Task { @MainActor in
                await teardown?.value
                for entry in waiting { entry.motion?.maintenanceEnded() }
            }
        }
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
