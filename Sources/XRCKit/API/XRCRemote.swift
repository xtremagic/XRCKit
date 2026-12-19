import Foundation
import Observation
import os

/// One XRC remote, chosen by the user, and its connection.
///
/// Create one instance per remote you want to use, keep it for as long as you need the remote, and
/// observe its properties from SwiftUI or UIKit. There is no shared instance.
///
/// Nothing happens when you create it: Bluetooth is used only after ``start()``, ``select()`` or
/// ``nearbyRemotes()``. XRCKit never connects to a remote the user didn't choose, and never falls back
/// to another remote while the selected one is away.
@MainActor
@Observable
public final class XRCRemote {
    // MARK: Observable state

    /// The selection mode in use, resolved when the remote was created. Never ``XRCSelectionMode/automatic``.
    public let selectionMode: XRCSelectionMode
    /// `XRCConfiguration.connectsAutomatically` as this remote was created with.
    let configuredToConnectAutomatically: Bool
    /// Whether Bluetooth can be used.
    public private(set) var availability: XRCAvailability = .notStarted
    /// The state of the connection to ``selection``.
    public private(set) var connectionState: XRCConnectionState = .noSelection
    /// The remote chosen by the user, remembered between launches. `nil` until the user chooses one.
    public private(set) var selection: XRCRemoteIdentity?
    /// What XRCKit learned about the selected remote at its latest connection: firmware version,
    /// support, capabilities. `nil` until the first connection; kept while disconnected, cleared when the
    /// selection changes.
    public private(set) var device: XRCDeviceInfo?
    /// The latest known state of the button; `nil` while it isn't known: not connected, or not reported
    /// yet by the remote (firmware 2.1.x can't report a state it hasn't seen change). A known state is never
    /// turned into an event.
    public private(set) var isButtonPressed: Bool?
    /// The latest known state of the magnetic sensor: true while a magnet is close. `nil` while it isn't
    /// known, like ``isButtonPressed``.
    public private(set) var isMagnetDetected: Bool?
    /// True while a haptic playback is in progress: from the moment the remote accepts a vibration, a
    /// pattern or ``identify()`` until it reports the end (see ``XRCHaptics``). Same as
    /// `haptics.isPlaying`.
    public var isVibrating: Bool { haptics.isPlaying }
    /// The last text the remote accepted on the current connection, `nil` before the first one, after a
    /// disconnection, and once an image replaced it (``XRCScreen/lastContent``). The remote never reports
    /// what its screen shows: see <doc:UsingTheScreen>.
    public internal(set) var lastScreenText: XRCScreenText? {
        get {
            if case .text(let text) = screen.lastContent { return text }
            return nil
        }
        set { screen.lastContent = newValue.map { .text($0) } }
    }
    /// Why and when the latest connection ended; `nil` if no connection has ended yet.
    public private(set) var lastDisconnection: XRCDisconnection?
    /// The remote's accelerometer and gyroscope, and the orientation XRCKit computes from them. Nothing is
    /// measured until a stream asks: see <doc:UsingMotion>.
    public let motion = XRCMotion()
    /// The remote's vibrations: patterns, library effects, playback state and capabilities. See
    /// <doc:UsingHaptics>.
    public let haptics = XRCHaptics()
    /// The remote's screen: texts, images and the transfer in progress. See <doc:UsingScreenImages>.
    public let screen = XRCScreen()

    // MARK: Private state

    @ObservationIgnored let backend: XRCBackend
    @ObservationIgnored let hub: EventHub
    @ObservationIgnored private let log: Logger?
    @ObservationIgnored private var isStarted = false
    /// ``pause()`` stopped a connection that was started: ``resume()`` starts it again.
    @ObservationIgnored private var isPaused = false
    /// The automatic connection planned at creation, run on the next turn of the main actor so that an
    /// instance discarded at once (a SwiftUI view's initial value evaluated again) never uses Bluetooth.
    /// Any call that starts, stops or changes the connection replaces it.
    @ObservationIgnored private var automaticStart: Task<Void, Never>?
    /// The picker's session was activated (AccessorySetupKit mode).
    @ObservationIgnored private var isPickerActivated = false
    /// The central is using Bluetooth: activated, and not released for the system picker since.
    @ObservationIgnored private var isCentralActive = false
    /// The system picker shown by ``select()``, while it is open.
    @ObservationIgnored private var picking: PickerSession?

    /// What happened while the system picker was open.
    private struct PickerSession {
        /// ``pause()`` was called, and not followed by ``resume()``.
        var pausedMeanwhile = false
    }
    /// Incremented whenever a connection ends or a new one begins; work from an older connection is dropped.
    @ObservationIgnored private(set) var epoch = 0
    @ObservationIgnored private(set) var link: Link?
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var waitingTimer: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var consecutiveFailures = 0
    @ObservationIgnored private var waiters: [UUID: CheckedContinuation<Result<Void, XRCError>, Never>] = [:]
    @ObservationIgnored private var waiterTimeouts: [UUID: Task<Void, Never>] = [:]
    /// Calls waiting for a connection, and their timers (resource tests).
    var waiterCount: Int { waiters.count + waiterTimeouts.count }
    @ObservationIgnored private var nearby: NearbySession?
    /// The open maintenance session, if any. Held weakly: a session released by its owner ends.
    @ObservationIgnored weak var maintenance: XRCMaintenanceSession?
    /// Turns off the notifications of the last ended maintenance session; awaited before a new one opens.
    @ObservationIgnored var maintenanceTeardown: Task<Void, Never>?
    /// A maintenance session is open on the connected remote, through this `XRCRemote` or another one of the
    /// process: public commands are refused.
    var isInMaintenance: Bool {
        maintenance?.isOpen == true || link.map { XRCMaintenanceSession.isOpen(on: $0.id) } == true
    }

    /// How long a connection may take before the state shows ``XRCConnectionState/waitingForRemote``.
    @ObservationIgnored package var connectingGracePeriod: Duration = .seconds(5)
    /// How long a stream in ``XRCTapMode/exclusive`` holds a tap, waiting for its double tap. Applies to
    /// streams created afterwards.
    @ObservationIgnored package var tapWindow: Duration = TapArbiter.defaultWindow

    struct Link {
        let id: UUID
        let epoch: Int
        let attributes: Set<UUID>
        var generation: ProtocolGeneration = .unsupported
        var capabilities: XRCCapabilities = .none
        var inputs = Inputs()
        var isReady = false
        /// The remote already reports exclusive gestures: streams don't hold its taps.
        var tapsAreExclusive = false
        /// Input notifications received while the connection was being prepared, applied in order after the
        /// initial state. With protocol 2.2, only records newer than the state read become events; with
        /// firmware 2.1.x, the usual rules apply (a level already reflected by the state read changes
        /// nothing).
        var pending: [(attribute: UUID, value: Data, receivedAt: ContinuousClock.Instant)] = []
    }

    /// Bounds the records kept while preparing.
    static let pendingLimit = 32

    /// Pause between the pulses of ``identify()``, and how long its text stays on screen.
    @ObservationIgnored package var identifyPulseInterval: Duration = .milliseconds(250)
    @ObservationIgnored package var identifyDisplayDuration: Duration = .seconds(3)
    /// Writes to the screen, by identify(), by maintenance and by images (at their start and end); lets
    /// identify() clear only its own text.
    @ObservationIgnored var screenWrites = 0
    /// The shortest time between two screen texts. A margin, not a measured limit: firmware 2.1.x takes one
    /// command per loop pass from a 10-message queue shared by every command, acknowledges a write before
    /// drawing it, and drops commands silently when the queue is full. Kept from an earlier package (200 ms,
    /// an estimate); to revisit only with measurements on a remote.
    @ObservationIgnored package var screenTextInterval: Duration = .milliseconds(200)
    @ObservationIgnored private var screenPending: ScreenRequest?
    @ObservationIgnored private var screenPump: Task<Void, Never>?
    @ObservationIgnored private var screenPumpToken: UUID?
    @ObservationIgnored private var screenNextWrite: ContinuousClock.Instant?

    /// The clock of this remote's engine (virtual with XRCKitTesting). For XRCKitUI.
    package var eventClock: any EventClock { backend.clock }

    /// The image being sent, and whether its caller cancelled it.
    @ObservationIgnored private var screenInFlight: (id: UUID, isCancelled: Bool)?
    /// The remotes whose image reception buffer is known to be empty: the last image this instance sent
    /// them was complete. Any other remote gets a reset before its next image: one never sent an image by
    /// this instance may hold an incomplete buffer (the app may have been relaunched while the remote kept
    /// running), and closing a connection on the iPhone doesn't prove the remote's link dropped.
    @ObservationIgnored var screenImageBufferEmpty: Set<UUID> = []
    /// The remotes known to hold an incomplete buffer: an image stopped midway, or written by a maintenance
    /// session. For them, a refused reset is an error; for a remote in an unknown state, the image is sent
    /// without it.
    @ObservationIgnored var screenImageBufferDirty: Set<UUID> = []
    /// The remotes whose reset got no answer (the write timed out and the connection was closed): their
    /// next images are sent without one, so that an iPhone that doesn't answer empty writes fails one image,
    /// not every image. Closing the connection after the timeout normally ends the link, which resets the
    /// remote's buffer.
    @ObservationIgnored var screenImageResetUnanswered: Set<UUID> = []
    /// Image writes made by maintenance sessions, so that a transfer they overlap doesn't clear the mark.
    @ObservationIgnored var maintenanceImageWrites = 0

    private struct ScreenRequest {
        let id: UUID
        let content: XRCScreenContent
        let epoch: Int
        let continuation: CheckedContinuation<Result<Void, XRCError>, Never>
    }
    /// Set when XRCKit itself drops a connection it couldn't prepare.
    @ObservationIgnored private var droppedAfterPreparationFailure = false

    // MARK: Creation

    /// Creates a remote.
    ///
    /// Without a remembered remote, nothing happens: no Bluetooth activity, no permission prompt. With one,
    /// XRCKit starts connecting to it at once if ``XRCConfiguration/connectsAutomatically`` is true (the
    /// default) and the app didn't disconnect it with ``disconnect()``; otherwise the remote stays
    /// ``XRCConnectionState/idle`` until ``start()``.
    public convenience init(configuration: XRCConfiguration = XRCConfiguration()) {
        let mode = Self.resolve(configuration.selectionMode, infoDictionary: Bundle.main.infoDictionary)
        let restoreIdentifier = configuration.selectionKey.map { "XRCKit.central.\($0)" } ?? "XRCKit.central"
        let central = CoreBluetoothCentral(
            restoreIdentifier: configuration.restoresConnectionInBackground ? restoreIdentifier : nil)
        self.init(
            configuration: configuration,
            resolvedMode: mode,
            backend: XRCBackend(central: central,
                                picker: Self.makePicker(for: mode, logging: configuration.isLoggingEnabled),
                                store: UserDefaultsSelectionStore(selectionKey: configuration.selectionKey)))
    }

    package init(configuration: XRCConfiguration, resolvedMode: XRCSelectionMode, backend: XRCBackend) {
        precondition(resolvedMode != .automatic, "the selection mode must be resolved")
        self.selectionMode = resolvedMode
        self.configuredToConnectAutomatically = configuration.connectsAutomatically
        self.backend = backend
        self.hub = EventHub(clock: backend.clock)
        self.log = configuration.isLoggingEnabled ? Logger(subsystem: "XRCKit", category: "remote") : nil
        self.selection = backend.store.selection
        self.connectionState = selection == nil ? .noSelection : .idle
        motion.remote = self
        haptics.remote = self
        screen.remote = self
        backend.central.onEvent = { [weak self] event in self?.handle(event) }
        backend.picker?.onKnownRemotes = { [weak self] known in self?.reconcile(known) }
        backend.picker?.onRemoval = { [weak self] id in self?.removedOutsideApp(id) }
        if configuration.connectsAutomatically, selection != nil, !backend.store.isDisconnectedOnRequest {
            connectionState = .connecting
            automaticStart = Task { [weak self] in
                guard !Task.isCancelled else { return }
                self?.startAutomatically()
            }
        }
    }

    private func startAutomatically() {
        guard automaticStart != nil else { return }
        automaticStart = nil
        guard selection != nil, !backend.store.isDisconnectedOnRequest else { return }
        log?.info("connecting automatically to the remembered remote")
        beginConnecting()
    }

    /// Replaces the automatic connection planned at creation. Returns whether one was planned.
    @discardableResult
    private func cancelAutomaticStart() -> Bool {
        guard let automaticStart else { return false }
        automaticStart.cancel()
        self.automaticStart = nil
        return true
    }

    package nonisolated static func resolve(_ mode: XRCSelectionMode, infoDictionary: [String: Any]?) -> XRCSelectionMode {
        guard mode == .automatic else { return mode }
        #if os(iOS)
        let supports = infoDictionary?["NSAccessorySetupKitSupports"] as? [String] ?? []
        return supports.contains("Bluetooth") ? .accessorySetupKit : .coreBluetooth
        #else
        return .coreBluetooth
        #endif
    }

    private static func makePicker(for mode: XRCSelectionMode, logging: Bool) -> (any XRCPicker)? {
        #if os(iOS) && canImport(AccessorySetupKit)
        mode == .accessorySetupKit
            ? AccessorySetupKitPicker(log: logging ? Logger(subsystem: "XRCKit", category: "picker") : nil) : nil
        #else
        nil
        #endif
    }

    // MARK: Lifecycle

    /// Connects to the remembered remote, if there is one, and keeps reconnecting to it.
    ///
    /// Use it when the user asks to connect: it cancels an earlier ``disconnect()``, so the remote is also
    /// connected automatically at the next launch. Without a selection, Bluetooth isn't used yet (no permission
    /// prompt) and nothing is connected: call ``select()``, or ``nearbyRemotes()`` and ``select(_:)``.
    /// Calling `start()` again has no further effect.
    public func start() {
        cancelAutomaticStart()
        if selection != nil, backend.store.isDisconnectedOnRequest { backend.store.isDisconnectedOnRequest = false }
        isPaused = false
        beginConnecting()
    }

    /// Starts connecting without changing what is remembered.
    private func beginConnecting() {
        let wasStarted = isStarted
        isStarted = true
        guard selection != nil else { return }
        activateIfNeeded()
        // Already started: a connection is established, pending or scheduled.
        if !wasStarted { requestConnection() }
    }

    /// Disconnects from the selected remote at the user's request, and stops reconnecting until ``start()``
    /// or a new selection. The selection is kept.
    ///
    /// The request is remembered: with ``XRCConfiguration/connectsAutomatically``, the remote isn't connected
    /// automatically at the next launch either. To let go of the remote for a while without remembering it,
    /// when the user didn't ask, use ``pause()``. A lost connection or the app's termination is never taken
    /// as a request.
    public func disconnect() {
        cancelAutomaticStart()
        if selection != nil { backend.store.isDisconnectedOnRequest = true }
        isPaused = false
        stopConnecting()
        log?.info("disconnected on request")
    }

    /// Lets go of the remote for a while, without remembering it: disconnects and stops reconnecting until
    /// ``resume()`` or ``start()``. The next launch connects as usual.
    ///
    /// Use it when the app lets go of the remote on its own, for example while it is in the background, so
    /// that the remote can go to sleep or serve another app or iPhone: Core Bluetooth keeps the connection
    /// of a suspended app. Use ``disconnect()`` when the user asks. Does nothing if XRCKit isn't connecting.
    public func pause() {
        // A remote chosen in the picker meanwhile waits for resume().
        picking?.pausedMeanwhile = true
        let wasPlanned = cancelAutomaticStart()
        guard isStarted || wasPlanned else { return }
        isPaused = true
        stopConnecting()
        log?.info("paused")
    }

    /// Connects again after ``pause()``. Does nothing otherwise: it never overrides ``disconnect()``.
    public func resume() {
        picking?.pausedMeanwhile = false
        guard isPaused else { return }
        isPaused = false
        log?.info("resumed")
        beginConnecting()
    }

    private func stopConnecting() {
        isStarted = false
        cancelTimers()
        let id = selection?.id
        endLink()
        if let id { backend.central.cancelConnection(id) }
        connectionState = selection == nil ? .noSelection : .idle
        resumeWaiters(.failure(.notConnected))
    }

    /// Forgets the selected remote: disconnects, and XRCKit no longer remembers or reconnects to it.
    ///
    /// In ``XRCSelectionMode/accessorySetupKit`` mode the remote is also removed from the system's list of
    /// accessories, which may affect other apps that use it; the system may ask the user to confirm.
    public func forget() {
        cancelAutomaticStart()
        guard let old = selection else { return }
        // Record the intent before cancelling: the cancellation reports a disconnection.
        selection = nil
        backend.store.selection = nil
        isPaused = false
        device = nil
        cancelTimers()
        endLink()
        backend.central.cancelConnection(old.id)
        if selectionMode == .accessorySetupKit, let picker = backend.picker {
            Task { await picker.remove(old.id) }
        }
        connectionState = .noSelection
        resumeWaiters(.failure(.noSelection))
        log?.info("selection forgotten")
    }

    /// Waits until the selected remote is connected and ready.
    /// - Throws: ``XRCError/noSelection``, ``XRCError/notConnected`` if XRCKit isn't started,
    ///   ``XRCError/timedOut``, or ``XRCError/cancelled`` if the calling task is cancelled.
    public func waitUntilConnected(timeout: Duration) async throws(XRCError) {
        if connectionState == .connected { return }
        guard selection != nil else { throw .noSelection }
        if availability == .unauthorized || availability == .unsupported { throw .bluetoothUnavailable(availability) }
        // A connection planned at creation counts as started.
        guard isStarted || automaticStart != nil else { throw .notConnected }
        let id = UUID()
        let result: Result<Void, XRCError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .failure(.cancelled))
                    return
                }
                waiters[id] = continuation
                let clock = backend.clock
                waiterTimeouts[id] = Task { [weak self] in
                    try? await clock.sleep(for: timeout)
                    guard !Task.isCancelled else { return }
                    self?.resumeWaiter(id, with: .failure(.timedOut))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resumeWaiter(id, with: .failure(.cancelled)) }
        }
        try result.get()
    }

    // MARK: Selection

    /// Shows the system accessory picker and connects to the remote the user chooses
    /// (``XRCSelectionMode/accessorySetupKit`` mode).
    ///
    /// The previously selected remote, if any, is released. If the user closes the picker, the current
    /// selection is kept and ``XRCError/selectionCancelled`` is thrown.
    ///
    /// AccessorySetupKit doesn't show its picker while the app uses Bluetooth with the permission granted at
    /// the system prompt, for example an app that used Core Bluetooth before adopting AccessorySetupKit.
    /// XRCKit then stops using Bluetooth while the picker is open: a connected remote is disconnected, and
    /// XRCKit connects again afterwards if the user closes the picker. A remote chosen while the app is
    /// paused (``pause()``) is connected at ``resume()``.
    @discardableResult
    public func select() async throws(XRCError) -> XRCRemoteIdentity {
        guard selectionMode == .accessorySetupKit else { throw .wrongSelectionMode }
        guard let picker = backend.picker else { throw .bluetoothUnavailable(.unsupported) }
        guard picking == nil else { throw .busy }
        activatePickerIfNeeded()
        picking = PickerSession()
        if isCentralActive, backend.central.holdsGlobalPermission { releaseCentralForPicker() }
        log?.info("showing the system picker")
        let result: Result<XRCRemoteIdentity, XRCError>
        do throws(XRCError) {
            result = .success(try await picker.pick())
        } catch {
            result = .failure(error)
        }
        let session = picking ?? PickerSession()
        picking = nil
        switch result {
        case .success(let identity):
            adopt(identity, connects: !session.pausedMeanwhile)
            return identity
        case .failure(let error):
            log?.info("picker closed: \(error.description, privacy: .public)")
            // Back to where the app is now: Bluetooth is used again only if it still wants the remembered
            // remote (started, not paused or disconnected meanwhile, still selected).
            if isStarted, selection != nil, !isCentralActive {
                activateIfNeeded()
                requestConnection()
            }
            throw error
        }
    }

    /// Remotes advertising nearby, strongest signal first (``XRCSelectionMode/coreBluetooth`` mode).
    ///
    /// Scanning runs while the stream is consumed and stops when it ends. A new call ends the previous
    /// stream. Remotes not seen for a few seconds leave the list. In AccessorySetupKit mode the stream
    /// ends immediately.
    public func nearbyRemotes() -> AsyncStream<[XRCNearbyRemote]> {
        let (stream, continuation) = AsyncStream<[XRCNearbyRemote]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard selectionMode == .coreBluetooth else {
            continuation.finish()
            return stream
        }
        endNearbySession()
        activateIfNeeded()
        let session = NearbySession(continuation: continuation, clock: backend.clock)
        nearby = session
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.endNearbySession(session) }
        }
        let clock = backend.clock
        session.pruning = Task { [weak self, session] in
            while !Task.isCancelled {
                try? await clock.sleep(for: .seconds(1))
                guard let self else {
                    // The remote is gone: end the stream instead of leaving its consumer waiting.
                    session.continuation.finish()
                    return
                }
                self.pruneNearby()
            }
        }
        backend.central.startScan()
        return stream
    }

    /// Selects a remote from ``nearbyRemotes()`` and connects to it (``XRCSelectionMode/coreBluetooth`` mode).
    /// Ends the nearby scan. The previously selected remote, if any, is released.
    public func select(_ remote: XRCNearbyRemote) async throws(XRCError) {
        guard selectionMode == .coreBluetooth else { throw .wrongSelectionMode }
        endNearbySession()
        adopt(XRCRemoteIdentity(id: remote.id, name: remote.name))
    }

    // MARK: Events and commands

    /// A new, independent stream of events from the selected remote.
    ///
    /// Each call returns a separate stream with its own options; give each consumer its own. Events are
    /// delivered once, in the order they were received, except that in ``XRCTapMode/exclusive`` a tap is
    /// held for a short window while other events are delivered at once (see ``XRCTapMode``). Nothing that
    /// happened while the remote was disconnected is delivered; changes notified while a connection is
    /// being prepared are delivered after its initial state is read. A tap still held when the connection
    /// ends is dropped.
    ///
    /// An event known to be older than `maximumAge` when your code reads it is dropped rather than
    /// delivered late (`nil` keeps every event). The age is counted from ``XRCEvent/occurredAt`` when the
    /// remote timestamps its events, from ``XRCEvent/receivedAt`` otherwise; in that case it doesn't include
    /// the time before the notification reached the device. The time a tap is deliberately held isn't
    /// counted; any other delay is. Each stream keeps at most the 32 most recent unread events.
    ///
    /// - Parameters:
    ///   - maximumAge: The age beyond which an event is dropped; `nil` keeps every event.
    ///   - taps: How taps and double taps are delivered. ``XRCTapMode/exclusive`` by default: one event per
    ///     gesture.
    public func events(maximumAge: Duration? = .seconds(1), taps: XRCTapMode = .exclusive) -> AsyncStream<XRCEvent> {
        hub.subscribe(maximumAge: maximumAge, tapWindow: taps == .exclusive ? tapWindow : nil)
    }

    /// Makes the remote vibrate: `haptics.play(XRCHapticPattern(vibration))`.
    ///
    /// Returns once the remote has accepted the vibration; ``isVibrating`` is then true until the remote
    /// reports its end. For patterns and library effects, see ``haptics``.
    /// - Throws: ``XRCError/busy`` while a playback is in progress (nothing is queued) or the remote is
    ///   reserved for another operation; ``XRCError/notConnected``, ``XRCError/unsupported(_:)``,
    ///   ``XRCError/incompatibleFirmware``, ``XRCError/cancelled``, or ``XRCError/communicationFailed(_:)``.
    public func vibrate(_ vibration: XRCVibration = .standard) async throws(XRCError) {
        try await haptics.play(XRCHapticPattern(vibration))
    }

    /// Makes the connected remote show which one it is: three strong pulses and, if it has a screen, its
    /// name for a few seconds.
    ///
    /// Use it when several remotes are nearby, to let the user check which one the app is using. Returns
    /// once the third pulse has been accepted; the pulses are a haptic playback (``isVibrating``) until the
    /// remote reports the end of the last one. If the calling task is cancelled, the remaining pulses aren't
    /// sent and the call throws ``XRCError/cancelled``. The name is cleared after a few seconds, unless the screen was written meanwhile.
    /// - Throws: like ``vibrate(_:)``: ``XRCError/busy`` while a playback is in progress.
    public func identify() async throws(XRCError) {
        let current = try readyLink(for: .vibration)
        let token = try haptics.reserveForIdentification()
        defer { haptics.release(token) }
        let central = backend.central
        if current.capabilities.supports(.screenText), let name = selection?.name {
            screenWrites += 1
            let shown = screenWrites
            let data = ScreenTextCodec.plain(name)
            try await central.write(data, to: GATT.screenText, on: current.id)
            if epoch == current.epoch {
                lastScreenText = XRCScreenText(plain: data)
                delayScreenWrites(by: screenTextInterval)
            }
            // Scheduled before the pulses, so that a failed pulse doesn't leave the name on the screen.
            scheduleIdentifyClear(epoch: current.epoch, shown: shown)
        }
        let pulseDuration: Duration = .milliseconds(100)
        let pulse = Data(FreeHapticCodec.bytes(level: 3, milliseconds: 100))
        try FreeHapticCodec.check(pulse, allowsSilentSteps: false)
        let expected = XRCHapticDuration.nominal(identifyPulseInterval * 2 + pulseDuration
                                                 + (haptics.capabilities.finalPulse ?? .zero))
        for index in 0..<3 {
            if index > 0 {
                do { try await backend.clock.sleep(for: identifyPulseInterval) } catch { throw .cancelled }
                guard epoch == current.epoch else { throw .notConnected }
            }
            // Before every pulse, the first included: a session may have opened during the name's write.
            if isInMaintenance { throw .busy }
            // Like play(_:): a cancelled task sends nothing more.
            if Task.isCancelled { throw .cancelled }
            try await haptics.send(pulse, to: GATT.freeHaptic, on: current.id)
            guard epoch == current.epoch else { throw .notConnected }
            haptics.identificationPulseAccepted(pulse: pulseDuration, expected: expected, epoch: current.epoch)
        }
    }

    private func scheduleIdentifyClear(epoch token: Int, shown: Int) {
        let delay = identifyDisplayDuration
        let clock = backend.clock
        Task { [weak self] in
            try? await clock.sleep(for: delay)
            // Not during a vibration: firmware 2.1.x would handle the write only after it.
            let haptics = self?.haptics
            // A playback may start between the wake-up and this task's turn.
            while let haptics, haptics.isBusy, !Task.isCancelled { await haptics.waitUntilIdle() }
            // Only if the same connection is up, no maintenance is in progress, and nothing else was written
            // to the screen meanwhile, is being sent (an image replaces the name) or is waiting to be.
            guard let self, self.epoch == token, self.screenWrites == shown, self.screenPending == nil,
                  self.screenInFlight == nil, !self.isInMaintenance, let link = self.link else { return }
            do {
                try await self.backend.central.write(ScreenTextCodec.blank, to: GATT.screenText, on: link.id)
                if self.epoch == token, self.screenWrites == shown {
                    self.lastScreenText = .blank
                    self.delayScreenWrites(by: self.screenTextInterval)
                }
            } catch {}
        }
    }

    // MARK: Screen

    /// Shows a text on the remote's screen, in place of what it showed.
    ///
    /// Returns once the remote has accepted the text, which then becomes ``lastScreenText``. The remote
    /// never reports what its screen shows: see <doc:UsingTheScreen>.
    ///
    /// Texts are written at least 200 ms apart, and not while a haptic playback requested through XRCKit is
    /// in progress (firmware 2.1.x handles no command while it vibrates).
    /// When a text is still waiting for its turn as a newer one arrives, the newer one replaces it, and the
    /// waiting call throws ``XRCError/superseded``.
    /// - Throws: ``XRCError/superseded``; ``XRCError/notConnected`` if the connection ends before the text is
    ///   written; ``XRCError/cancelled`` if the calling task is cancelled while the text waits;
    ///   ``XRCError/unsupported(_:)`` for a remote without a screen; ``XRCError/incompatibleFirmware``,
    ///   ``XRCError/busy``, or ``XRCError/communicationFailed(_:)``.
    public func showText(_ text: XRCScreenText) async throws(XRCError) {
        try await showOnScreen(.text(text))
    }

    /// Queues `content` for the screen pump, replacing what was waiting.
    func showOnScreen(_ content: XRCScreenContent) async throws(XRCError) {
        let feature: XRCFeature
        switch content {
        case .text: feature = .screenText
        case .image: feature = .screenImage
        }
        let current = try readyLink(for: feature)
        let id = UUID()
        let result: Result<Void, XRCError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .failure(.cancelled))
                    return
                }
                screenPending?.continuation.resume(returning: .failure(.superseded))
                screenPending = ScreenRequest(id: id, content: content, epoch: current.epoch, continuation: continuation)
                screen.pending = content
                startScreenPump()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelScreenRequest(id) }
        }
        try result.get()
    }

    /// Clears the remote's screen: shows ``XRCScreenText/blank``.
    /// - Throws: like ``showText(_:)``.
    public func clearScreen() async throws(XRCError) {
        try await showText(.blank)
    }

    private func cancelScreenRequest(_ id: UUID) {
        if screenInFlight?.id == id { screenInFlight?.isCancelled = true }
        guard let pending = screenPending, pending.id == id else { return }
        screenPending = nil
        screen.pending = nil
        pending.continuation.resume(returning: .failure(.cancelled))
    }

    private func startScreenPump() {
        guard screenPump == nil else { return }
        let token = UUID()
        screenPumpToken = token
        screenPump = Task { [weak self] in await self?.runScreenPump(token) }
    }

    /// Writes the waiting text or image, one at a time and `screenTextInterval` apart, until none is waiting.
    private func runScreenPump(_ token: UUID) async {
        defer {
            if screenPumpToken == token {
                screenPump = nil
                screenPumpToken = nil
            }
        }
        while !Task.isCancelled, screenPending != nil {
            // Again after each wait: a vibration may have started meanwhile.
            while true {
                if let next = screenNextWrite, backend.clock.now < next {
                    do { try await backend.clock.sleep(until: next) } catch { return }
                } else if haptics.isBusy {
                    await haptics.waitUntilIdle()
                    if Task.isCancelled { return }
                } else {
                    break
                }
            }
            guard !Task.isCancelled, let request = screenPending else { return }
            screenPending = nil
            screen.pending = nil
            guard request.epoch == epoch, let link, link.isReady else {
                request.continuation.resume(returning: .failure(.notConnected))
                continue
            }
            if isInMaintenance {
                request.continuation.resume(returning: .failure(.busy))
                continue
            }
            screenWrites += 1
            let result: Result<Void, XRCError>
            switch request.content {
            case .text(let text):
                do {
                    try await backend.central.write(text.encoded, to: GATT.screenText, on: link.id)
                    result = .success(())
                } catch {
                    result = .failure(error)
                }
            case .image(let image):
                result = await sendImage(image, request: request, link: link)
            }
            if request.epoch == epoch {
                delayScreenWrites(by: screenTextInterval)
                if case .success = result { screen.lastContent = request.content }
            }
            request.continuation.resume(returning: result)
        }
    }

    /// Sends an image: a reset of the remote's reception buffer (an empty write) when it may hold an
    /// incomplete image, then the bitmap in order, one acknowledged write at a time. Stops at the first
    /// refused write, at a disconnection, a maintenance session or a cancellation: the remote may keep an
    /// incomplete buffer, which the next image's reset discards.
    private func sendImage(_ image: XRCScreenImage, request: ScreenRequest, link: Link) async -> Result<Void, XRCError> {
        let packetLength = min(max(backend.central.maximumWriteLength(on: link.id), 20), 512)
        let needsReset = !screenImageBufferEmpty.contains(link.id) && !screenImageResetUnanswered.contains(link.id)
        var resetRefused = false
        let wasKnownDirty = screenImageBufferDirty.contains(link.id)
        let packets = ScreenImageCodec.packets(image.bitmap, packetLength: packetLength, reset: needsReset)
        // Dirty until the last byte is acknowledged.
        screenImageBufferEmpty.remove(link.id)
        screenImageBufferDirty.insert(link.id)
        let maintenanceWrites = maintenanceImageWrites
        screenInFlight = (request.id, false)
        screen.transfer = XRCScreenImageTransfer(id: request.id, image: image, acknowledgedByteCount: 0,
                                                 packetLength: packetLength, writeCount: packets.count,
                                                 startedAt: backend.clock.now)
        defer {
            if screenInFlight?.id == request.id { screenInFlight = nil }
            if screen.transfer?.id == request.id { screen.transfer = nil }
            // The completed image, or an incomplete buffer: identify() mustn't clear either.
            screenWrites += 1
        }
        for (index, packet) in packets.enumerated() {
            if index > 0 {
                guard request.epoch == epoch, link.id == self.link?.id else { return .failure(.notConnected) }
                if isInMaintenance { return .failure(.busy) }
                if screenInFlight?.isCancelled == true { return .failure(.cancelled) }
            }
            do {
                try await backend.central.write(packet, to: GATT.screenImage, on: link.id)
            } catch {
                // A refused reset of a buffer that is probably empty: send the image anyway.
                if needsReset, index == 0, !wasKnownDirty, request.epoch == epoch,
                   ![.notConnected, .cancelled, .timedOut].contains(error) {
                    log?.error("screen image reset refused")
                    resetRefused = true
                    continue
                }
                if needsReset, index == 0, error == .timedOut {
                    log?.error("screen image reset unanswered: later images are sent without one")
                    screenImageResetUnanswered.insert(link.id)
                }
                return .failure(error)
            }
            if request.epoch == epoch { screen.transfer?.acknowledgedByteCount += packet.count }
        }
        guard request.epoch == epoch else { return .failure(.notConnected) }
        if maintenanceImageWrites == maintenanceWrites {
            screenImageBufferDirty.remove(link.id)
            // Without a reset, the image may have landed after leftover bytes: the buffer's state stays
            // unknown, and the next image tries a reset again.
            if !resetRefused { screenImageBufferEmpty.insert(link.id) }
        }
        return .success(())
    }

    /// No screen text is written before `duration` from now (or later, if already so).
    private func delayScreenWrites(by duration: Duration) {
        let end = backend.clock.now + duration
        if let next = screenNextWrite, next >= end { return }
        screenNextWrite = end
    }

    /// Ends the screen requests of a connection that ended.
    private func endScreenRequests() {
        screenPump?.cancel()
        screenPump = nil
        screenPumpToken = nil
        screenNextWrite = nil
        lastScreenText = nil
        screen.pending = nil
        screen.transfer = nil
        screenInFlight = nil
        if let pending = screenPending {
            screenPending = nil
            pending.continuation.resume(returning: .failure(.notConnected))
        }
    }

    /// The ready connection, if commands are accepted, and if it offers `feature`.
    private func readyLink(for feature: XRCFeature) throws(XRCError) -> Link {
        let link = try commandLink()
        guard link.capabilities.supports(feature) else { throw .unsupported(feature) }
        return link
    }

    /// The ready connection, if commands are accepted.
    func commandLink() throws(XRCError) -> Link {
        guard availability == .poweredOn || availability == .notStarted else { throw .bluetoothUnavailable(availability) }
        guard selection != nil else { throw .noSelection }
        guard let link, link.isReady else { throw .notConnected }
        if isInMaintenance { throw .busy }
        guard link.generation != .unsupported else { throw .incompatibleFirmware }
        return link
    }

    /// Attributes whose notifications the engine itself uses: inputs, the end of haptic playbacks, and the
    /// sensors motion streams need.
    var engineAttributes: Set<UUID> { motion.activeAttributes.union([GATT.event, GATT.inputEvents, GATT.playHaptic]) }

    func logMotion(_ message: String) {
        log?.notice("\(message, privacy: .public)")
    }

    func logHaptics(_ message: String) {
        log?.error("\(message, privacy: .public)")
    }

    // MARK: Connection management

    /// Activates the picker's session and the central. While the system picker is open, the central is
    /// left inactive: AccessorySetupKit may refuse to show its picker while it is active (see ``select()``),
    /// and ``select()`` activates it once the picker closes, if the app still needs it.
    private func activateIfNeeded() {
        activatePickerIfNeeded()
        guard !isCentralActive, picking == nil else { return }
        isCentralActive = true
        backend.central.activate()
    }

    private func activatePickerIfNeeded() {
        guard !isPickerActivated else { return }
        isPickerActivated = true
        backend.picker?.activate()
    }

    /// Stops using Bluetooth while the system picker is open, without changing what the app asked for:
    /// the selection, ``disconnect()``, ``pause()`` and the started state stay as they are.
    private func releaseCentralForPicker() {
        log?.info("Bluetooth released while the system picker is open")
        cancelTimers()
        endLink()
        backend.central.deactivate()
        isCentralActive = false
        availability = .notStarted
        if selection == nil {
            connectionState = .noSelection
        } else {
            connectionState = isStarted ? .connecting : .idle
        }
    }

    /// Adopts a remote the user chose. `connects` false (paused meanwhile): it is remembered, and connected at
    /// ``resume()``.
    private func adopt(_ identity: XRCRemoteIdentity, connects: Bool = true) {
        cancelAutomaticStart()
        let old = selection
        if connects, old?.id == identity.id, isStarted, link != nil { return }
        // Record the intent before cancelling the previous remote: the cancellation reports a disconnection.
        selection = identity
        backend.store.selection = identity
        // A new selection is a request to connect.
        backend.store.isDisconnectedOnRequest = false
        if let old, old.id != identity.id {
            device = nil
            cancelTimers()
            endLink()
            backend.central.cancelConnection(old.id)
        }
        consecutiveFailures = 0
        log?.info("remote selected")
        guard connects else {
            isPaused = true
            if isStarted { stopConnecting() } else { connectionState = .idle }
            return
        }
        isPaused = false
        isStarted = true
        activateIfNeeded()
        requestConnection()
    }

    /// Asks Bluetooth to connect to the selected remote. After a lost connection the state stays
    /// ``XRCConnectionState/waitingForRemote`` until the remote is back.
    private func requestConnection(afterLoss: Bool = false) {
        guard isStarted, let selection, link == nil else { return }
        if availability == .notStarted {
            // Bluetooth is being activated; the connection is requested once it is on.
            connectionState = .connecting
            return
        }
        guard availability == .poweredOn, !afterLoss else {
            connectionState = .waitingForRemote
            if availability == .poweredOn { backend.central.connect(selection.id) }
            return
        }
        connectionState = .connecting
        backend.central.connect(selection.id)
        startWaitingTimer()
    }

    private func startWaitingTimer() {
        waitingTimer?.cancel()
        let token = epoch
        let grace = connectingGracePeriod
        let clock = backend.clock
        waitingTimer = Task { [weak self] in
            try? await clock.sleep(for: grace)
            guard !Task.isCancelled, let self, self.epoch == token, self.connectionState == .connecting else { return }
            self.connectionState = .waitingForRemote
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        guard isStarted, selection != nil else { return }
        connectionState = .waitingForRemote
        consecutiveFailures += 1
        // An unexpected disconnection is retried at once; repeated failures back off up to 10 s.
        let delay: Duration = consecutiveFailures <= 1 ? .zero : .seconds(min(10, 1 << min(consecutiveFailures - 2, 4)))
        let token = epoch
        let clock = backend.clock
        reconnectTask = Task { [weak self] in
            if delay > .zero { try? await clock.sleep(for: delay) }
            guard !Task.isCancelled, let self, self.epoch == token else { return }
            self.requestConnection(afterLoss: true)
        }
    }

    private func cancelTimers() {
        waitingTimer?.cancel()
        reconnectTask?.cancel()
        waitingTimer = nil
        reconnectTask = nil
    }

    /// Ends the current connection's state. Never emits an event. A connection that was established is
    /// recorded in ``lastDisconnection`` with `reason`.
    private func endLink(_ reason: XRCDisconnection.Reason = .requested) {
        if link != nil { lastDisconnection = XRCDisconnection(reason: reason, date: Date()) }
        droppedAfterPreparationFailure = false
        epoch += 1
        preparation?.cancel()
        preparation = nil
        link = nil
        isButtonPressed = nil
        isMagnetDetected = nil
        haptics.connectionEnded()
        maintenance?.close()
        maintenance = nil
        hub.connectionEnded()
        endScreenRequests()
        motion.connectionEnded()
    }

    // MARK: Bluetooth events

    private func handle(_ event: XRCCentralEvent) {
        // A released central reports nothing more; a late event of its manager is dropped.
        guard isCentralActive else { return }
        switch event {
        case .availabilityChanged(let value):
            availabilityChanged(value)
        case let .discovered(id, name, held, strength):
            nearby?.update(XRCNearbyRemote(id: id, name: name, isButtonHeld: held, signalStrength: strength))
        case let .connected(id, attributes):
            connected(id, attributes: attributes)
        case .connectionFailed(let id):
            guard id == selection?.id, link == nil else { return }
            log?.error("connection failed")
            scheduleReconnect()
        case .disconnected(let id):
            disconnected(id)
        case let .valueUpdated(id, attribute, value, receivedAt):
            valueUpdated(id, attribute: attribute, value: value, receivedAt: receivedAt)
        }
    }

    private func availabilityChanged(_ value: XRCAvailability) {
        let old = availability
        availability = value
        log?.info("availability \(value.description, privacy: .public)")
        if value != .poweredOn {
            if link != nil { endLink(.bluetoothUnavailable) }
            waitingTimer?.cancel()
            reconnectTask?.cancel()
            if selection == nil {
                connectionState = .noSelection
            } else {
                connectionState = isStarted ? .waitingForRemote : .idle
            }
            if value == .unauthorized || value == .unsupported { resumeWaiters(.failure(.bluetoothUnavailable(value))) }
        } else if old != .poweredOn {
            if nearby != nil { backend.central.startScan() }
            requestConnection()
        }
    }

    private func connected(_ id: UUID, attributes: Set<UUID>) {
        // Rule: never adopt a connection to a remote that isn't the selected one.
        guard isStarted, id == selection?.id else {
            backend.central.cancelConnection(id)
            return
        }
        if let link, link.id == id { return }   // duplicate report
        waitingTimer?.cancel()
        epoch += 1
        link = Link(id: id, epoch: epoch, attributes: attributes)
        connectionState = .connecting
        let token = epoch
        preparation = Task { [weak self] in await self?.prepare(token) }
    }

    /// Detects the protocol, reads what the remote supports and the current state of its inputs. No event
    /// is emitted for the initial state.
    private func prepare(_ token: Int) async {
        guard let current = link, current.epoch == token else { return }
        let prepared: PreparedLink
        do throws(XRCError) {
            prepared = try await ProtocolSupport.prepare(LinkIO(central: backend.central, id: current.id,
                                                                attributes: current.attributes))
        } catch {
            guard epoch == token else { return }
            log?.error("preparation failed: \(error.description, privacy: .public)")
            // Drop this connection; the disconnection that follows retries with back-off.
            droppedAfterPreparationFailure = true
            backend.central.cancelConnection(current.id)
            return
        }
        guard epoch == token, var ready = link else { return }
        ready.generation = prepared.generation
        ready.capabilities = prepared.device.capabilities
        ready.inputs = prepared.inputs
        ready.tapsAreExclusive = prepared.tapsAreExclusive
        ready.isReady = true
        let pending = ready.pending
        ready.pending = []
        link = ready
        consecutiveFailures = 0
        device = prepared.device
        publishInputs()
        connectionState = .connected
        log?.info("connected; firmware \(prepared.device.firmwareVersion ?? "unknown", privacy: .public), \(prepared.device.support.description, privacy: .public)")
        resumeWaiters(.success(()))
        // Records notified while preparing: those newer than the state just read are real events.
        for item in pending { inputReported(item.attribute, value: item.value, receivedAt: item.receivedAt) }
        motion.connectionReady()
    }

    private func disconnected(_ id: UUID) {
        guard id == selection?.id else { return }
        let wasLinked = link != nil
        endLink(droppedAfterPreparationFailure ? .preparationFailed : .connectionLost)
        if isStarted {
            if wasLinked { log?.info("remote disconnected") }
            scheduleReconnect()
        } else {
            connectionState = .idle
        }
    }

    private func valueUpdated(_ id: UUID, attribute: UUID, value: Data, receivedAt: ContinuousClock.Instant) {
        guard var current = link, current.id == id else { return }
        guard current.isReady else {
            // While preparing, keep input notifications; they are applied once the initial state is known.
            // Beyond the limit, the oldest are dropped: the newest carry the current levels, and protocol 2.2
            // counts the dropped ones as missed.
            if attribute == GATT.event || attribute == GATT.inputEvents {
                if current.pending.count >= Self.pendingLimit { current.pending.removeFirst() }
                current.pending.append((attribute, value, receivedAt))
                link = current
            }
            return
        }
        if attribute == GATT.accelerometer || attribute == GATT.gyroscope {
            motion.received(value, from: attribute, at: receivedAt)
        } else if attribute == GATT.playHaptic {
            haptics.endReported(value)
        } else {
            inputReported(attribute, value: value, receivedAt: receivedAt)
        }
        maintenance?.deliver(value, from: attribute)
    }

    /// Applies an input notification of the ready connection. The only place events are produced.
    private func inputReported(_ attribute: UUID, value: Data, receivedAt: ContinuousClock.Instant) {
        guard var current = link, current.isReady else { return }
        let outputs: [Inputs.Output]
        switch (current.generation, attribute) {
        case (.legacy21, GATT.event):
            outputs = current.inputs.applyLegacy(value)
        case (.v22, GATT.inputEvents):
            guard let record = InputEventRecord(value) else { return }
            let before = current.inputs
            outputs = current.inputs.apply(record).map { [$0] } ?? []
            if before.lastSequence != current.inputs.lastSequence, let last = before.lastSequence,
               record.sequence &- last > 1 {
                log?.notice("\(Int(record.sequence &- last) - 1, privacy: .public) input event(s) not received")
            }
        default:
            return
        }
        link = current
        publishInputs()
        for output in outputs {
            hub.yield(XRCEvent(kind: output.kind, receivedAt: receivedAt, sequence: output.sequence),
                      arbitrate: !current.tapsAreExclusive)
        }
    }

    /// Copies the connection's input states to the observable properties.
    private func publishInputs() {
        let inputs = link?.inputs
        if isButtonPressed != inputs?.button { isButtonPressed = inputs?.button }
        if isMagnetDetected != inputs?.magnet { isMagnetDetected = inputs?.magnet }
    }

    // MARK: Waiters

    private func resumeWaiter(_ id: UUID, with result: Result<Void, XRCError>) {
        waiterTimeouts.removeValue(forKey: id)?.cancel()
        waiters.removeValue(forKey: id)?.resume(returning: result)
    }

    private func resumeWaiters(_ result: Result<Void, XRCError>) {
        let all = waiters
        waiters = [:]
        for timeout in waiterTimeouts.values { timeout.cancel() }
        waiterTimeouts = [:]
        for continuation in all.values { continuation.resume(returning: result) }
    }

    // MARK: Accessory list (AccessorySetupKit)

    private func reconcile(_ known: [XRCRemoteIdentity]) {
        guard let selection, !known.contains(where: { $0.id == selection.id }) else { return }
        removedOutsideApp(selection.id)
    }

    private func removedOutsideApp(_ id: UUID) {
        guard id == selection?.id else { return }
        cancelAutomaticStart()
        log?.info("selected remote removed outside the app")
        selection = nil
        backend.store.selection = nil
        isPaused = false
        device = nil
        cancelTimers()
        endLink()
        backend.central.cancelConnection(id)
        connectionState = .noSelection
        resumeWaiters(.failure(.noSelection))
    }

    /// Released by its owner: its timers stop, its nearby-remotes stream ends, and a playback in progress
    /// ends on XRCKit's side, so that no task keeps waiting for a remote that no longer exists.
    isolated deinit {
        automaticStart?.cancel()
        cancelTimers()
        for timer in waiterTimeouts.values { timer.cancel() }
        endNearbySession()
        haptics.connectionEnded()
    }

    // MARK: Nearby remotes

    private func endNearbySession(_ session: NearbySession? = nil) {
        guard let current = nearby, session == nil || current === session else { return }
        nearby = nil
        current.pruning?.cancel()
        current.continuation.finish()
        backend.central.stopScan()
    }

    private func pruneNearby() {
        nearby?.prune(olderThan: .seconds(4))
    }
}

/// One nearby-remotes stream.
@MainActor
final class NearbySession {
    let continuation: AsyncStream<[XRCNearbyRemote]>.Continuation
    var pruning: Task<Void, Never>?
    private let clock: any EventClock
    private var entries: [UUID: (remote: XRCNearbyRemote, seen: ContinuousClock.Instant)] = [:]

    init(continuation: AsyncStream<[XRCNearbyRemote]>.Continuation, clock: any EventClock) {
        self.continuation = continuation
        self.clock = clock
    }

    func update(_ remote: XRCNearbyRemote) {
        entries[remote.id] = (remote, clock.now)
        publish()
    }

    func prune(olderThan age: Duration) {
        let before = entries.count
        let now = clock.now
        entries = entries.filter { now - $0.value.seen <= age }
        if entries.count != before { publish() }
    }

    private func publish() {
        continuation.yield(entries.values.map(\.remote).sorted { $0.signalStrength > $1.signalStrength })
    }
}
