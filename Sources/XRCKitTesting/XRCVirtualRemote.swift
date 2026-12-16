import Foundation
import Observation
import XRCKit

/// A remote that exists only in an ``XRCSimulator``: its own identity, firmware, inputs, screen, haptics
/// and motion sensors.
///
/// Physical actions (``pressButton()``, ``tap()``, ``setMagnet(_:)``…) go through the virtual firmware,
/// which notifies connected apps with the bytes a real remote would send. What apps send (texts, images,
/// vibrations) is decoded the way the firmware decodes it, and recorded here.
///
/// Firmware 2.1.x handles commands one at a time in its main loop, which a vibration blocks. The virtual
/// remote does the same, from the firmware's source: taps during a vibration are lost (the accelerometer's
/// interrupts are off); a button or magnet change is reported once, after it, with the state at that
/// moment; commands received meanwhile wait in a queue of 10, and the ones that don't fit are lost
/// without an error (``droppedCommands``).
@MainActor
@Observable
public final class XRCVirtualRemote: Identifiable {
    /// How a playback ends on its own.
    public enum PlaybackEnd: Hashable, Sendable {
        /// After its length on the simulator's clock (the default). Effects whose length isn't documented
        /// last ``XRCVirtualRemote/undocumentedEffectDuration``.
        case afterDuration
        /// At once, for tests that aren't about playback.
        case immediately
        /// Only when ``XRCVirtualRemote/finishPlayback()`` is called.
        case manually
    }

    /// Ways the remote or its link can misbehave, to test how an app copes.
    public struct Faults: Hashable, Sendable {
        /// Connection attempts fail (out of reach, or refused).
        public var refusesConnections = false
        /// Notifications of inputs (button, magnet, taps) are lost.
        public var dropsInputNotifications = false
        /// Notifications reach the app this late.
        public var notificationDelay: Duration = .zero
        /// Write responses come back this late. Beyond 10 seconds, writes time out like Core Bluetooth's.
        public var writeResponseDelay: Duration = .zero
        /// Write responses never come back: every command times out after 10 seconds.
        public var withholdsWriteResponses = false
        /// Every command is refused with this error, like an ATT error.
        public var refusesCommands: XRCError?
        /// The remote doesn't report the end of its playbacks: apps must estimate them.
        public var hidesPlaybackEnd = false
        /// Empty writes are refused, so the screen image buffer can't be reset (whether iOS sends empty
        /// writes isn't verified on hardware).
        public var refusesEmptyWrites = false
        /// Empty writes get no response: they time out after 10 seconds, and the connection drops, like
        /// Core Bluetooth's (whether iOS sends empty writes isn't verified on hardware).
        public var ignoresEmptyWrites = false
        /// Another app keeps its own connection to the remote: when this app disconnects, the radio link
        /// stays up and the remote doesn't see the disconnection.
        public var linkHeldByAnotherApp = false

        public init() {}
    }

    public nonisolated let id: UUID
    /// The name the remote advertises.
    public var name: String
    /// The firmware. Set it before connecting: a change during a connection applies at once, which no real
    /// remote does.
    public var firmware: XRCVirtualFirmware
    /// Received signal strength in dBm, as advertised.
    public var signalStrength = -60
    /// Misbehaviors to simulate. None by default.
    public var faults = Faults()
    /// How playbacks end. Default: ``PlaybackEnd/afterDuration``.
    public var playbackEnd: PlaybackEnd = .afterDuration
    /// The length counted for library effects whose length isn't documented.
    public var undocumentedEffectDuration: Duration = .milliseconds(100)
    /// Motion readings per second while a scenario plays: about 20 for firmware 2.1.2, as measured.
    public var motionRate: Double = 20

    // MARK: State

    /// Whether the remote is turned on.
    public private(set) var isPoweredOn = true
    /// Whether the remote is within reach: it advertises and accepts connections.
    public var isInRange: Bool {
        get { inRange }
        set { newValue ? returnToRange() : leaveRange() }
    }
    /// Whether at least one app is connected.
    public var isConnected: Bool { connectionCount > 0 }
    /// The apps connected right now.
    public private(set) var connectionCount = 0
    public private(set) var isButtonPressed = false
    public private(set) var isMagnetPresent = false
    /// The screen, as the firmware draws it.
    public let screen = XRCVirtualScreen()
    /// The playbacks received, oldest first.
    public private(set) var playbacks: [XRCVirtualHapticPlayback] = []
    /// Forgets what the remote recorded so far, so that a long session (a demo, a preview left running)
    /// doesn't keep it in memory: the ended ``playbacks``, ``refusals``, ``droppedCommands``,
    /// ``malformedWrites``, the screen's earlier contents (``XRCVirtualScreen/history``) and the commands
    /// it received.
    ///
    /// Nothing about the remote's state changes: its connections and ``connectionCount``, power, range,
    /// button, magnet, motion, the playback in progress (``currentPlayback``), the screen's current content
    /// and an image received in part, the commands waiting while a vibration blocks the firmware, and the
    /// sequence stored in its haptic driver. Records start again from empty.
    public func clearHistory() {
        playbacks = playbacks.filter { $0.end == nil }
        refusals = []
        droppedCommands = []
        malformedWrites = []
        hapticCommands = []
        playedSequences = []
        screen.clearHistory()
    }

    /// The playback in progress.
    public var currentPlayback: XRCVirtualHapticPlayback? { playbacks.last { $0.end == nil } }
    /// Whether the motor runs. On firmware 2.1.x the firmware does nothing else meanwhile: taps are lost,
    /// input changes are reported at the end, commands wait in a queue of 10.
    public private(set) var isVibrating = false
    /// The last acceleration sent, in g, in the remote's axes.
    public private(set) var acceleration: XRCMotionVector?
    /// The last rotation rate sent, in degrees per second.
    public private(set) var rotationRate: XRCMotionVector?
    /// Whether an app receives accelerometer readings (its firmware sends them only then).
    public var isStreamingAcceleration: Bool {
        _ = subscriptionRevision
        return world?.isSubscribed(self, to: FirmwareAttribute.accelerometer) == true
    }
    /// Whether an app receives gyroscope readings.
    public var isStreamingRotation: Bool {
        _ = subscriptionRevision
        return world?.isSubscribed(self, to: FirmwareAttribute.gyroscope) == true
    }
    /// Commands refused by the remote or its link, oldest first (the last 1000).
    public private(set) var refusals: [XRCVirtualRefusal] = []
    /// Firmware 2.1.x: commands lost because its queue of 10 was full during a vibration. The app got no
    /// error: the write was acknowledged before the queue was tried.
    public private(set) var droppedCommands: [String] = []
    /// Writes the firmware handles in a way the app can't have meant, such as an effect sequence shorter
    /// than 8 bytes (the firmware plays undefined bytes after it) or a text cut at 50 bytes.
    public private(set) var malformedWrites: [String] = []
    /// Changes when an app turns notifications on or off.
    private var subscriptionRevision = 0
    /// Firmware 2.1.x stopped handling Bluetooth and its inputs (an endless effect), until it is turned off.
    public private(set) var isUnresponsive = false

    // MARK: Internal state

    @ObservationIgnored private var inRange = true
    @ObservationIgnored weak var world: XRCSimulator?
    @ObservationIgnored private var motionTask: Task<Void, Never>?
    @ObservationIgnored private var playbackTimer: Task<Void, Never>?

    /// Released: no motion reading or playback end is left waiting on the simulator's clock.
    isolated deinit {
        motionTask?.cancel()
        playbackTimer?.cancel()
    }
    @ObservationIgnored private var nextPlaybackID = 0
    /// Firmware 2.1.x: the main loop's queue of 10 commands, while a vibration blocks it.
    @ObservationIgnored private var loopQueue: [LoopCommand] = []
    /// Firmware 2.1.x: the button or the magnet changed during a vibration: reported once, after it, with
    /// the state at that moment.
    @ObservationIgnored private var buttonChangedWhileBlocked = false
    @ObservationIgnored private var magnetChangedWhileBlocked = false

    private enum LoopCommand {
        case vibration(XRCVirtualHapticPlayback.Content, XRCVirtualHapticPlayback.Length)
        case sequence(Data)
        case play
        case text(XRCVirtualScreen.Content)
        case image
        case subscription
        case disconnection

        var name: String {
            switch self {
            case .vibration: "vibration"
            case .sequence: "effect sequence"
            case .play: "play"
            case .text: "screen text"
            case .image: "screen image"
            case .subscription: "motion subscription"
            case .disconnection: "disconnection"
            }
        }
    }

    static let loopQueueCapacity = 10
    static let recordLimit = 1000
    @ObservationIgnored private var heldWrites: [CheckedContinuation<Void, Never>] = []

    /// Protocol 2.2: sequence number of the last event, boot identifier, milliseconds since boot.
    package private(set) var sequence: UInt8 = 0
    package private(set) var bootID: UInt32 = 0x1000
    package var uptime: UInt32 = 0
    /// Firmware 2.1.x: the Event value, `nil` until the first change since boot.
    package private(set) var eventState: UInt8?
    /// Haptic commands received, decoded (engine tests).
    package private(set) var hapticCommands: [SimulatedHapticCommand] = []
    /// The sequencer's 8 bytes, kept between connections (firmware 2.1.x: RTC memory).
    package private(set) var storedSequence = Data([1, 0, 0, 0, 0, 0, 0, 0])
    /// The sequences actually played: what the sequencer held when Play arrived.
    package private(set) var playedSequences: [Data] = []
    /// Protocol 2.2 (§ 6.0): a haptic write during a vibration is refused with `0x80` busy.
    package var rejectsHapticsWhileVibrating = false
    /// Called after each accepted write, with its attribute.
    @ObservationIgnored package var afterWrite: ((UUID) -> Void)?
    /// The longest write in one packet (ATT MTU − 3): 182 with the 185-byte MTU iOS usually negotiates.
    package var maximumWriteLength = 182
    /// Writes to these attributes wait for ``releaseHeldWrite()`` before the remote receives them.
    package var holdsWrites: Set<UUID> = []
    package var heldWriteCount: Int { heldWrites.count }
    /// Notifications sent by `afterWrite` reach the app before the write returns.
    package var notifiesBeforeWriteReturns = false
    /// Error returned by the next write (then cleared).
    package var nextWriteError: XRCError?
    /// Errors returned by every write to an attribute, until removed.
    package var writeErrors: [UUID: XRCError] = [:]
    /// Number of upcoming reads that fail.
    package var failingReads = 0
    /// Errors returned when notifications of an attribute are turned on or off, until removed.
    package var notificationErrors: [UUID: XRCError] = [:]
    /// Called after the input state has been read, before the read completes.
    @ObservationIgnored package var afterInputStateRead: (() -> Void)?
    /// Attributes beyond those of its firmware (maintenance tests).
    package var extraAttributes: Set<UUID> = []
    /// Values returned by reads of attributes other than the public ones.
    package var extraValues: [UUID: Data] = [:]
    /// Called for every accepted write to one of `extraAttributes` (maintenance tests).
    @ObservationIgnored package var extraWriteHandler: ((UUID, Data) -> Void)?
    /// Called when the remote's last connection ends, or it powers off (maintenance tests).
    @ObservationIgnored package var onLinkEnded: (() -> Void)?

    init(id: UUID, name: String, firmware: XRCVirtualFirmware) {
        self.id = id
        self.name = name
        self.firmware = firmware
    }

    // MARK: Attributes

    package var attributes: Set<UUID> {
        let commands: Set<UUID> = [FirmwareAttribute.freeHaptic, FirmwareAttribute.hapticSequence,
                                   FirmwareAttribute.playHaptic, FirmwareAttribute.screenText,
                                   FirmwareAttribute.accelerometer, FirmwareAttribute.gyroscope]
        switch firmware.generation {
        case .draft:
            return extraAttributes.union(commands).union([FirmwareAttribute.screenImage, FirmwareAttribute.firmwareRevision,
                                                          FirmwareAttribute.capabilities, FirmwareAttribute.inputState,
                                                          FirmwareAttribute.inputEvents, FirmwareAttribute.clock])
        case .legacy(let version):
            var all = extraAttributes.union(commands).union([FirmwareAttribute.event, FirmwareAttribute.led])
            if version != nil { all.formUnion([FirmwareAttribute.screenImage, FirmwareAttribute.updateStatus]) }
            return all
        case .unrecognized:
            return extraAttributes.union([FirmwareAttribute.freeHaptic])
        }
    }

    package var isLegacy: Bool { firmware.isLegacy }

    package func value(of attribute: UUID) -> Data? {
        switch (firmware.generation, attribute) {
        case (.draft(_, let major, let minor, let features), FirmwareAttribute.capabilities):
            DraftRecord.capabilities(major: major, minor: minor, features: features)
        case (.draft(let version, _, _, _), FirmwareAttribute.firmwareRevision):
            Data(version.utf8)
        case (.draft, FirmwareAttribute.inputState):
            DraftRecord.inputState(button: isButtonPressed, magnet: isMagnetPresent, sequence: sequence, bootID: bootID)
        case (.legacy, FirmwareAttribute.event):
            eventState.map { Data([$0]) } ?? Data()
        case (.legacy(let version?), FirmwareAttribute.updateStatus):
            // State, error, progress (8 bytes), then the version marker's text.
            Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + Array(version.utf8))
        default:
            extraValues[attribute]
        }
    }

    // MARK: Button, magnet, taps

    /// Presses the button and keeps it down.
    public func pressButton() { setButton(true) }
    /// Releases the button.
    public func releaseButton() { setButton(false) }
    /// Presses and releases the button.
    public func click() {
        setButton(true)
        setButton(false)
    }

    /// A tap on the remote.
    public func tap() { notifyPulse(kind: DraftRecord.tapKind, legacyFlag: LegacyFlag.tap) }

    /// A double tap. Like the remote's accelerometer chip, the firmware reports the first touch as a tap
    /// at once, then the double tap at the second touch.
    public func doubleTap() {
        tap()
        notifyDoubleTap()
    }

    /// `count` taps in a row, reported the way the chip reports them: a tap, then every second touch as a
    /// double tap (three taps: tap, double tap, tap).
    public func taps(_ count: Int) {
        for index in 0..<max(count, 0) {
            if index % 2 == 0 { tap() } else { notifyDoubleTap() }
        }
    }

    /// Brings a magnet near the remote, or takes it away.
    public func setMagnet(_ present: Bool) {
        guard present != isMagnetPresent else { return }
        isMagnetPresent = present
        if isLoopBlocked {
            magnetChangedWhileBlocked = true
            return
        }
        report(kind: DraftRecord.magnetKind, state: present, legacyFlag: LegacyFlag.magnet)
    }

    package func press() { setButton(true) }
    package func release() { setButton(false) }

    package func setButton(_ pressed: Bool) {
        guard pressed != isButtonPressed else { return }
        isButtonPressed = pressed
        if isLoopBlocked {
            buttonChangedWhileBlocked = true
            return
        }
        report(kind: DraftRecord.buttonKind, state: pressed, legacyFlag: LegacyFlag.button)
    }

    /// Firmware 2.1.x during a vibration: its main loop waits for the motor.
    private var isLoopBlocked: Bool { isLegacy && isVibrating }

    /// A double-tap notification alone, without the tap that precedes it on hardware.
    package func notifyDoubleTap() { notifyPulse(kind: DraftRecord.doubleTapKind, legacyFlag: LegacyFlag.doubleTap) }

    /// The button is held when the remote starts (the press that wakes it): firmware 2.1.x never saw the
    /// change, so its Event value doesn't show it, and the state stays unknown to apps. Call it before
    /// the remote is turned on or connected; it does nothing to a remote already connected.
    public func holdButtonAtStart() {
        guard connectionCount == 0 else { return }
        isButtonPressed = true
    }

    /// A magnet is present when the remote starts; firmware 2.1.x apps don't know it until it changes.
    /// Call it before the remote is turned on or connected; it does nothing to a remote already connected.
    public func magnetAtStart() {
        guard connectionCount == 0 else { return }
        isMagnetPresent = true
    }

    package func holdAtBoot() { holdButtonAtStart() }
    package func magnetAtBoot() { magnetAtStart() }

    // MARK: Power and range

    /// Takes the remote out of reach: connections drop (a supervision timeout), it no longer advertises.
    public func leaveRange() {
        guard inRange else { return }
        inRange = false
        if isPoweredOn { world?.remoteLeft(self) }
    }

    /// Brings the remote back within reach: pending connection requests complete.
    public func returnToRange() {
        guard !inRange else { return }
        inRange = true
        if isPoweredOn { world?.remoteReturned(self) }
    }

    /// Turns the remote off: connections drop, playbacks stop, the screen goes dark. The button and the
    /// magnet stay as they physically are.
    public func powerOff() {
        guard isPoweredOn else { return }
        if inRange { world?.remoteLeft(self) }
        isPoweredOn = false
        resetForBoot()
        onLinkEnded?()
    }

    /// Turns the remote on: a new boot begins (on firmware 2.1.x, apps don't know the button and the
    /// magnet until they change).
    public func powerOn() {
        guard !isPoweredOn else { return }
        isPoweredOn = true
        if inRange { world?.remoteReturned(self) }
    }

    /// Restarts the remote: the connection drops, a new boot begins.
    public func restart() {
        powerOff()
        powerOn()
    }

    private func resetForBoot() {
        stopMotion()
        interruptPlayback()
        isUnresponsive = false
        loopQueue = []
        buttonChangedWhileBlocked = false
        magnetChangedWhileBlocked = false
        screen.pendingDrawCount = 0
        bootID &+= 1
        sequence = 0
        uptime = 0
        eventState = nil
        screen.powerCycled()
    }

    // MARK: Motion

    /// Sends one accelerometer reading, in g, in the remote's axes, if an app receives them.
    public func setAcceleration(_ value: XRCMotionVector) {
        acceleration = value
        send(SensorValue.encode(remoteX: value.x, y: value.y, z: value.z), from: FirmwareAttribute.accelerometer)
    }

    /// Sends one gyroscope reading, in degrees per second, in the remote's axes, if an app receives them.
    public func setRotationRate(_ value: XRCMotionVector) {
        rotationRate = value
        send(SensorValue.encode(remoteX: value.x, y: value.y, z: value.z), from: FirmwareAttribute.gyroscope)
    }

    /// Plays a motion scenario: readings at ``motionRate`` on the simulator's clock, sent while an app
    /// receives them. Once the scenario is over, the remote keeps sending its last reading, as a remote
    /// left where it is keeps streaming, until ``stopMotion()`` or the next scenario. Like firmware 2.1.x,
    /// no reading is sent while the motor runs.
    ///
    /// A virtual remote sends motion readings only while a scenario plays; a real one sends them whenever
    /// an app asks.
    public func startMotion(_ scenario: XRCMotionScenario) {
        stopMotion()
        guard let world else { return }
        let clock = world.timeSource
        let interval = Duration.milliseconds(max(1, Int((1000 / max(motionRate, 0.1)).rounded())))
        let start = clock.now
        isPlayingMotion = true
        motionTask = Task { [weak self] in
            var tick = start
            while !Task.isCancelled {
                let elapsed = tick - start
                guard self?.emit(scenario.reading(at: elapsed), ended: scenario.duration.map { elapsed >= $0 } ?? false) == true
                else { return }
                tick += interval
                do { try await clock.sleep(until: tick) } catch { return }
            }
        }
    }

    private func emit(_ reading: XRCMotionScenario.Reading, ended: Bool) -> Bool {
        if ended { isPlayingMotion = false }
        if !(isVibrating && isLegacy) {
            setAcceleration(reading.acceleration)
            setRotationRate(reading.rotationRate)
        }
        return true
    }

    /// Whether a motion scenario is in progress (not over yet).
    public private(set) var isPlayingMotion = false

    /// Stops sending motion readings. The last values stay in ``acceleration`` and ``rotationRate``.
    public func stopMotion() {
        motionTask?.cancel()
        motionTask = nil
        isPlayingMotion = false
    }

    /// At rest in `position`: sends 1 g away from the ground once (no rotation).
    public func place(_ position: XRCOrientation.Position) {
        setAcceleration(XRCMotionScenario.up(position))
        setRotationRate(XRCMotionVector(x: 0, y: 0, z: 0))
    }

    package func sendAcceleration(_ value: XRCMotionVector) { setAcceleration(value) }
    package func sendAcceleration(x: Double, y: Double, z: Double) { setAcceleration(XRCMotionVector(x: x, y: y, z: z)) }
    package func sendRotationRate(x: Double, y: Double, z: Double) { setRotationRate(XRCMotionVector(x: x, y: y, z: z)) }
    package func rest(_ position: XRCOrientation.Position) { setAcceleration(XRCMotionScenario.up(position)) }

    // MARK: Playback

    /// Ends the playback in progress: the remote reports it (unless ``Faults/hidesPlaybackEnd``), then
    /// firmware 2.1.x sends the input notifications, draws the screen content and starts the haptic
    /// commands held meanwhile. Does nothing if no playback is in progress.
    public func finishPlayback() {
        guard isVibrating, !isUnresponsive else { return }
        endPlayback()
    }

    /// Engine tests: the remote reports an end, whether or not it plays (a late or extra report).
    package func finishVibration() { endPlayback() }

    private func endPlayback() {
        playbackTimer?.cancel()
        playbackTimer = nil
        isVibrating = false
        if let index = playbacks.lastIndex(where: { $0.end == nil }) {
            playbacks[index].end = .finished
            playbacks[index].endedAt = world?.timeSource.now
        }
        if !faults.hidesPlaybackEnd {
            world?.notify(from: self, attribute: FirmwareAttribute.playHaptic, value: Data([0]))
        }
        guard isLegacy else { return }
        // The main loop runs again: first the input flags raised meanwhile, each reported once with the
        // current state, then the queued commands, until one blocks it again.
        if buttonChangedWhileBlocked {
            buttonChangedWhileBlocked = false
            report(kind: DraftRecord.buttonKind, state: isButtonPressed, legacyFlag: LegacyFlag.button)
        }
        if magnetChangedWhileBlocked {
            magnetChangedWhileBlocked = false
            report(kind: DraftRecord.magnetKind, state: isMagnetPresent, legacyFlag: LegacyFlag.magnet)
        }
        while !isVibrating, !loopQueue.isEmpty {
            perform(loopQueue.removeFirst())
        }
        screen.pendingDrawCount = loopQueue.count { if case .text = $0 { true } else if case .image = $0 { true } else { false } }
    }

    /// Firmware 2.1.x: a command reaches the main loop's queue; while a vibration blocks the loop, it
    /// waits there, and a command that doesn't fit is lost.
    private func enqueue(_ command: LoopCommand) {
        guard isLoopBlocked else {
            perform(command)
            return
        }
        guard loopQueue.count < Self.loopQueueCapacity else {
            droppedCommands.append(command.name)
            if droppedCommands.count > Self.recordLimit { droppedCommands.removeFirst() }
            return
        }
        loopQueue.append(command)
        if case .text = command { screen.pendingDrawCount += 1 }
        if case .image = command { screen.pendingDrawCount += 1 }
    }

    private func perform(_ command: LoopCommand) {
        switch command {
        case .vibration(let content, let length):
            startPlayback(content, length: length)
        case .sequence(let bytes):
            storedSequence = bytes
        case .play:
            playedSequences.append(storedSequence)
            let slots = EffectSequenceBytes.slots(storedSequence)
            startPlayback(.effects(slots), length: length(ofEffects: slots))
        case .text(let content):
            screen.draw(content)
        case .image:
            // The queued message points to the shared copy of the last complete image: it draws what that
            // copy holds now.
            screen.drawLatestImage()
        case .subscription:
            break
        case .disconnection:
            // Firmware 2.1.1 and later clear the screen when the app disconnects; the first 2.1 build doesn't.
            if firmware.version != nil { screen.draw(.blank) }
        }
    }

    package var finishesVibrationsAutomatically: Bool {
        get { playbackEnd == .immediately }
        set { playbackEnd = newValue ? .immediately : .manually }
    }

    package var reportsPlaybackEnd: Bool {
        get { !faults.hidesPlaybackEnd }
        set { faults.hidesPlaybackEnd = !newValue }
    }

    private func interruptPlayback() {
        playbackTimer?.cancel()
        playbackTimer = nil
        isVibrating = false
        loopQueue = []
        if let index = playbacks.lastIndex(where: { $0.end == nil }) {
            playbacks[index].end = .interrupted
            playbacks[index].endedAt = world?.timeSource.now
        }
    }

    private func startPlayback(_ content: XRCVirtualHapticPlayback.Content, length: XRCVirtualHapticPlayback.Length) {
        // A new command replaces a playback in progress (the firmware restarts the motor).
        if let index = playbacks.lastIndex(where: { $0.end == nil }) {
            playbacks[index].end = .finished
            playbacks[index].endedAt = world?.timeSource.now
        }
        playbackTimer?.cancel()
        nextPlaybackID += 1
        playbacks.append(XRCVirtualHapticPlayback(id: nextPlaybackID, content: content, length: length,
                                                  startedAt: world?.timeSource.now ?? .now))
        if playbacks.count > 200 { playbacks.removeFirst(playbacks.count - 200) }
        isVibrating = true
        if case .endless = length, isLegacy {
            // Firmware 2.1.x waits for the end of the sequence in a loop: it stops handling everything.
            isUnresponsive = true
            return
        }
        switch playbackEnd {
        case .immediately:
            Task { @MainActor [weak self] in self?.finishPlayback() }
        case .manually:
            break
        case .afterDuration:
            guard let duration = length.duration, let clock = world?.timeSource else { return }
            let end = clock.now + duration
            playbackTimer = Task { [weak self] in
                do { try await clock.sleep(until: end) } catch { return }
                self?.finishPlayback()
            }
        }
    }

    private func length(ofEffects slots: [XRCVirtualHapticPlayback.Slot]) -> XRCVirtualHapticPlayback.Length {
        var total: Duration = .zero
        var estimated = false
        for slot in slots {
            switch slot {
            case .wait(let duration):
                total += duration
            case .effect(118):
                return .endless
            case .effect(let number):
                if let duration = EffectSequenceBytes.documentedDurations[number] {
                    total += duration
                } else {
                    total += undocumentedEffectDuration
                    estimated = true
                }
            }
        }
        return estimated ? .estimated(total) : .known(total)
    }

    // MARK: Receiving

    /// The error a write gets from the remote itself (protocol 2.2: `0x80` busy during a vibration).
    package func refusal(of attribute: UUID, data: Data) -> XRCError? {
        if let error = faults.refusesCommands { return error }
        if data.isEmpty, faults.refusesEmptyWrites { return .communicationFailed("ATT error 13") }
        guard case .draft = firmware.generation, rejectsHapticsWhileVibrating, isVibrating,
              [FirmwareAttribute.freeHaptic, FirmwareAttribute.hapticSequence, FirmwareAttribute.playHaptic].contains(attribute)
        else { return nil }
        return .busy
    }

    package func recordRefusal(of attribute: UUID, error: XRCError) {
        refusals.append(XRCVirtualRefusal(command: Self.commandName(attribute), error: error))
        if refusals.count > Self.recordLimit { refusals.removeFirst() }
    }

    /// An app turned notifications on or off. Firmware 2.1.x passes motion subscriptions through its
    /// main loop's queue.
    func subscriptionChanged(_ attribute: UUID) {
        subscriptionRevision &+= 1
        if isLegacy, attribute == FirmwareAttribute.accelerometer || attribute == FirmwareAttribute.gyroscope {
            enqueue(.subscription)
        }
    }

    private func recordMalformed(_ description: String) {
        malformedWrites.append(description)
        if malformedWrites.count > Self.recordLimit { malformedWrites.removeFirst() }
    }

    static func commandName(_ attribute: UUID) -> String {
        switch attribute {
        case FirmwareAttribute.freeHaptic: "vibration"
        case FirmwareAttribute.hapticSequence: "effect sequence"
        case FirmwareAttribute.playHaptic: "play"
        case FirmwareAttribute.screenText: "screen text"
        case FirmwareAttribute.screenImage: "screen image"
        default: "write \(attribute.uuidString.prefix(8))"
        }
    }

    /// Called by the central for every accepted write.
    package func received(_ data: Data, on attribute: UUID) {
        guard !isUnresponsive else { return }
        switch attribute {
        case FirmwareAttribute.freeHaptic:
            if data.count > FreeHapticBytes.maximumLength {
                recordMalformed("vibration of \(data.count) bytes: cut at \(FreeHapticBytes.maximumLength)")
            }
            let steps = FreeHapticBytes.steps(data)
            hapticCommands.append(.vibration(data.prefix { $0 != 0 }.map { .init(level: $0 >> 6, milliseconds: Int($0 & 0x3F) * 20 + 20) }))
            let total = steps.reduce(Duration.zero) { $0 + $1.duration } + FreeHapticBytes.finalStep
            enqueue(.vibration(.vibration(steps), .known(total)))
        case FirmwareAttribute.hapticSequence:
            hapticCommands.append(.sequence(data))
            if isLegacy, data.count != 8 {
                // The firmware copies at most 8 bytes into a message it doesn't clear: the rest is undefined.
                recordMalformed("effect sequence of \(data.count) bytes: the firmware writes 8, the rest undefined")
            }
            var bytes = [UInt8](storedSequence)
            for (index, byte) in data.prefix(8).enumerated() { bytes[index] = byte }
            enqueue(.sequence(Data(bytes)))
        case FirmwareAttribute.playHaptic where data.first == 0x01:
            hapticCommands.append(.play)
            enqueue(.play)
        case FirmwareAttribute.screenText:
            if data.count > 50 { recordMalformed("screen text of \(data.count) bytes: cut at 50") }
            enqueue(.text(screen.receivedText(data)))
        case FirmwareAttribute.screenImage:
            if screen.receivedImageBytes(data) { enqueue(.image) }
        default:
            if extraAttributes.contains(attribute) { extraWriteHandler?(attribute, data) }
        }
    }

    /// Notifies an attribute. Firmware 2.1.x sends nothing while a vibration blocks its main loop.
    package func send(_ value: Data, from attribute: UUID) {
        guard isPoweredOn, !isUnresponsive else { return }
        if isLoopBlocked { return }
        world?.notify(from: self, attribute: attribute, value: value)
    }

    /// A Button record of this remote (protocol 2.2), for injected notifications.
    package func buttonRecord(_ pressed: Bool, sequence: UInt8) -> Data {
        DraftRecord.inputEvent(kind: DraftRecord.buttonKind, state: pressed, sequence: sequence, edgeTime: 0, bootID: bootID)
    }

    private func report(kind: UInt8, state: Bool, legacyFlag: UInt8) {
        guard isPoweredOn else { return }
        if isLegacy {
            var flags = eventState ?? 0
            if state { flags |= legacyFlag } else { flags &= ~legacyFlag }
            eventState = flags
            sendInput(Data([flags]), from: FirmwareAttribute.event)
        } else {
            sequence &+= 1
            uptime &+= 10
            sendInput(DraftRecord.inputEvent(kind: kind, state: state, sequence: sequence, edgeTime: uptime, bootID: bootID),
                      from: FirmwareAttribute.inputEvents)
        }
    }

    private func notifyPulse(kind: UInt8, legacyFlag: UInt8) {
        guard isPoweredOn else { return }
        // Firmware 2.1.x turns the accelerometer's interrupts off while the motor runs: taps are lost.
        if isLoopBlocked { return }
        if isLegacy {
            // Set, notified, then cleared without a notification.
            sendInput(Data([(eventState ?? 0) | legacyFlag]), from: FirmwareAttribute.event)
            if eventState == nil { eventState = 0 }
        } else {
            sequence &+= 1
            uptime &+= 10
            sendInput(DraftRecord.inputEvent(kind: kind, state: true, sequence: sequence, edgeTime: uptime, bootID: bootID),
                      from: FirmwareAttribute.inputEvents)
        }
    }

    private func sendInput(_ value: Data, from attribute: UUID) {
        if faults.dropsInputNotifications { return }
        send(value, from: attribute)
    }

    // MARK: Held writes (engine tests)

    package func hold() async { await withCheckedContinuation { heldWrites.append($0) } }

    /// The connection ended: held writes go on, and fail because it ended.
    func releaseHeldWrites() {
        let held = heldWrites
        heldWrites = []
        for continuation in held { continuation.resume() }
    }

    /// Lets the oldest held write reach the remote (or fail, if the connection ended meanwhile).
    package func releaseHeldWrite() {
        guard !heldWrites.isEmpty else { return }
        heldWrites.removeFirst().resume()
    }

    package func failWrites(to attribute: UUID, with error: XRCError) { writeErrors[attribute] = error }

    package var linkHeldByAnotherApp: Bool {
        get { faults.linkHeldByAnotherApp }
        set { faults.linkHeldByAnotherApp = newValue }
    }

    // Kept for the engine tests' names.
    package var imageWrites: [Data] { screen.imageWrites }
    package var drawnImages: [Data] { screen.completedImages }
    package var screenTextWrites: [Data] { screen.textWrites }

    // MARK: Connections

    func connectionStarted() {
        connectionCount += 1
    }

    /// Called when a connection with this remote ends. `cancelledByApp`: the app closed it; the radio link
    /// may stay up if another app holds it.
    func connectionEnded(cancelledByApp: Bool = false) {
        connectionCount = max(0, connectionCount - 1)
        if cancelledByApp && faults.linkHeldByAnotherApp { return }
        guard connectionCount == 0 else { return }
        onLinkEnded?()
        if isVibrating { interruptPlaybackKeepingMotor() }
        screen.connectionEnded()
        if isLegacy {
            enqueue(.disconnection)
        } else {
            screen.draw(.blank)
        }
    }

    /// The link dropped while the motor ran: the motor finishes on its own, but no app hears the end.
    private func interruptPlaybackKeepingMotor() {
        if let index = playbacks.lastIndex(where: { $0.end == nil }) {
            playbacks[index].end = .interrupted
            playbacks[index].endedAt = world?.timeSource.now
        }
    }
}

/// A haptic command a virtual remote received, decoded (engine tests).
package enum SimulatedHapticCommand: Equatable {
    /// Free Haptic: the steps, strength 0–3 and milliseconds.
    case vibration([SimulatedStep])
    /// Haptic Sequence: the 8 bytes written.
    case sequence(Data)
    /// Play Haptic.
    case play

    package struct SimulatedStep: Equatable {
        package let level: UInt8
        package let milliseconds: Int
        package init(level: UInt8, milliseconds: Int) {
            self.level = level
            self.milliseconds = milliseconds
        }
    }
}
