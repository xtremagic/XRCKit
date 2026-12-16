import Foundation
@testable import XRCKit

// Internal test doubles: a simulated radio environment with any number of remotes, a Bluetooth central,
// a system picker and a selection store. Not a public testing product.

/// Firmware behaviour of a simulated remote.
enum SimulatedFirmware {
    /// Protocol 2.2 (revised): Device Information, Capabilities, Input State, Input Events and the command
    /// characteristics of the features declared.
    case v22(version: String = "2.2.0", major: UInt8 = 2, minor: UInt8 = 2, features: UInt32 = SimulatedFirmware.allFeatures)
    /// Firmware 2.1.x as in the 2.1.2 firmware source: Event, LED, haptics, motion, screen text, screen image
    /// and the update service whose Status reports `version`. `version: nil` is the first 2.1 build:
    /// no update service, no screen image.
    case legacy(version: String? = "2.1.2")
    /// Attributes only; nothing XRCKit knows.
    case unknown

    static let legacy212 = SimulatedFirmware.legacy(version: "2.1.2")
    static let allFeatures: UInt32 = 0b1111_1111_1111
    /// Protocol 2.2 with silent pauses (Capabilities bit 13).
    static let v22WithPauses = SimulatedFirmware.v22(features: allFeatures | CapabilitiesRecord.vibrationPauses)
}

/// A haptic command a simulated remote received, decoded.
enum SimulatedHapticCommand: Equatable {
    /// Free Haptic: the steps, strength 0–3 and milliseconds.
    case vibration([SimulatedStep])
    /// Haptic Sequence: the 8 bytes written.
    case sequence(Data)
    /// Play Haptic.
    case play

    struct SimulatedStep: Equatable {
        let level: UInt8
        let milliseconds: Int
    }
}

@MainActor
final class SimulatedRemote {
    let id: UUID
    let name: String
    var firmware: SimulatedFirmware
    var isInRange = true
    var signalStrength = -60
    /// Physical states.
    private(set) var isButtonPressed = false
    private(set) var isMagnetPresent = false
    /// Protocol 2.2: sequence number of the last event, boot identifier, milliseconds since boot.
    private(set) var sequence: UInt8 = 0
    private(set) var bootID: UInt32 = 0x1000
    var uptime: UInt32 = 0
    /// Firmware 2.1.x: the Event value, `nil` until the first change since boot.
    private(set) var eventState: UInt8?
    /// Firmware 2.1.x: while a vibration plays, the firmware's loop is blocked: input notifications wait.
    /// Protocol 2.2: a haptic write meanwhile is refused with `0x80` busy.
    private(set) var isVibrating = false
    /// The haptic commands received, in order.
    private(set) var hapticCommands: [SimulatedHapticCommand] = []
    /// The sequencer's 8 bytes, kept by the remote between connections (firmware 2.1.x: RTC memory).
    private(set) var storedSequence = Data([1, 0, 0, 0, 0, 0, 0, 0])
    /// The sequences actually played: what the sequencer held when Play arrived.
    private(set) var playedSequences: [Data] = []
    /// Whether the remote notifies the end of a playback on Play Haptic (both generations do).
    var reportsPlaybackEnd = true
    /// Protocol 2.2 (§ 6.0): a haptic write during a vibration is refused with `0x80` busy. Off by default,
    /// since simulated vibrations end only with ``finishVibration()``.
    var rejectsHapticsWhileVibrating = false
    /// Ends every vibration on its own, right after the command, for tests that aren't about playback.
    var finishesVibrationsAutomatically = false
    /// Called after each accepted write, with its attribute.
    var afterWrite: ((UUID) -> Void)?
    /// The longest write in one packet (ATT MTU − 3): 182 with the 185-byte MTU iOS usually negotiates.
    var maximumWriteLength = 182
    /// Screen Image as firmware 2.1.1+ receives it (`BLE.cpp`, `ScreenImageCallbacks::onWrite`): a 1024-byte
    /// buffer filled at an offset; an empty write resets the offset; a write that would overflow is dropped
    /// and resets it; a full buffer is queued for drawing and the offset starts over; a disconnection resets
    /// it. Nothing is notified.
    private(set) var imageBuffer = [UInt8](repeating: 0, count: 1024)
    private(set) var imageOffset = 0
    /// Every write to Screen Image, in order.
    private(set) var imageWrites: [Data] = []
    /// The complete images the firmware queued for drawing, in order.
    private(set) var drawnImages: [Data] = []
    /// Every write to Screen Text, in order.
    private(set) var screenTextWrites: [Data] = []
    /// Writes to these attributes wait for ``releaseHeldWrite()`` before the remote receives them.
    var holdsWrites: Set<UUID> = []
    private var heldWrites: [CheckedContinuation<Void, Never>] = []
    /// The writes waiting for ``releaseHeldWrite()``.
    var heldWriteCount: Int { heldWrites.count }
    func hold() async { await withCheckedContinuation { heldWrites.append($0) } }
    /// Lets the oldest held write reach the remote (or fail, if the connection ended meanwhile).
    func releaseHeldWrite() {
        guard !heldWrites.isEmpty else { return }
        heldWrites.removeFirst().resume()
    }
    /// Another app keeps its own connection: when the iPhone app cancels its connection, the radio link
    /// stays up and the remote sees no disconnection.
    var linkHeldByAnotherApp = false
    /// Called when the connection with this remote ends.
    func connectionEnded(cancelledByApp: Bool = false) {
        if cancelledByApp && linkHeldByAnotherApp { return }
        imageOffset = 0
    }
    /// Notifications sent by `afterWrite` reach the app before the write returns (Core Bluetooth can deliver
    /// a notification before the write response).
    var notifiesBeforeWriteReturns = false
    private var heldNotifications: [(UUID, Data)] = []
    /// Error returned by the next write (then cleared).
    var nextWriteError: XRCError?
    /// Errors returned by every write to an attribute, until removed.
    var writeErrors: [UUID: XRCError] = [:]
    func failWrites(to attribute: UUID, with error: XRCError) { writeErrors[attribute] = error }
    /// Number of upcoming reads that fail.
    var failingReads = 0
    /// Errors returned when notifications of an attribute are turned on or off, until removed.
    var notificationErrors: [UUID: XRCError] = [:]
    /// Called after the input state has been read for a central (Input State or Event), before the read
    /// completes.
    var afterInputStateRead: (() -> Void)?
    /// Attributes beyond those of its firmware (maintenance tests).
    var extraAttributes: Set<UUID> = []
    /// Values returned by reads of attributes other than the public ones.
    var extraValues: [UUID: Data] = [:]
    weak var world: SimulatedWorld?

    init(id: UUID = UUID(), name: String, firmware: SimulatedFirmware) {
        self.id = id
        self.name = name
        self.firmware = firmware
    }

    var attributes: Set<UUID> {
        let commands: Set<UUID> = [GATT.freeHaptic, GATT.hapticSequence, GATT.playHaptic, GATT.screenText,
                                   GATT.accelerometer, GATT.gyroscope]
        switch firmware {
        case .v22:
            return extraAttributes.union(commands).union([GATT.screenImage, GATT.firmwareRevision, GATT.capabilities,
                                                          GATT.inputState, GATT.inputEvents, GATT.clock])
        case .legacy(let version):
            let led = UUID(uuidString: "88100A4D-1F98-4AB7-9151-8B3FFB990168")!
            var all = extraAttributes.union(commands).union([GATT.event, led])
            if version != nil { all.formUnion([GATT.screenImage, GATT.updateStatus]) }
            return all
        case .unknown:
            return extraAttributes.union([GATT.freeHaptic])
        }
    }

    var isLegacy: Bool { if case .legacy = firmware { true } else { false } }

    func value(of attribute: UUID) -> Data? {
        switch (firmware, attribute) {
        case (.v22(_, let major, let minor, let features), GATT.capabilities):
            CapabilitiesRecord(major: major, minor: minor, features: features).data
        case (.v22(let version, _, _, _), GATT.firmwareRevision):
            Data(version.utf8)
        case (.v22, GATT.inputState):
            InputStateRecord(button: isButtonPressed, magnet: isMagnetPresent, sequence: sequence, bootID: bootID).data
        case (.legacy, GATT.event):
            eventState.map { Data([$0]) } ?? Data()
        case (.legacy(let version?), GATT.updateStatus):
            Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + Array(version.utf8))
        default:
            extraValues[attribute]
        }
    }

    // MARK: Physical actions

    func press() { setButton(true) }
    func release() { setButton(false) }

    func setButton(_ pressed: Bool) {
        guard pressed != isButtonPressed else { return }
        isButtonPressed = pressed
        report(.button, state: pressed, legacyBit: 0x01)
    }

    func setMagnet(_ present: Bool) {
        guard present != isMagnetPresent else { return }
        isMagnetPresent = present
        report(.magnet, state: present, legacyBit: 0x02)
    }

    func tap() { pulse(.tap, legacyBit: 0x04) }
    func doubleTap() { pulse(.doubleTap, legacyBit: 0x08) }

    /// Firmware 2.1.x: the button is held when the remote starts (the press that wakes it): the firmware
    /// never saw the change, so its Event value doesn't show it.
    func holdAtBoot() {
        isButtonPressed = true
    }

    /// Firmware 2.1.x: a magnet is present when the remote starts.
    func magnetAtBoot() {
        isMagnetPresent = true
    }

    /// Restarts the remote: the connection drops, a new boot begins (2.2: new boot identifier, sequence
    /// from 0; 2.1.x: Event value empty again).
    func restart() {
        leaveRange()
        bootID &+= 1
        sequence = 0
        uptime = 0
        eventState = nil
        returnToRange()
    }

    /// The vibration in progress ends: the remote reports it on Play Haptic, then (firmware 2.1.x) sends the
    /// input notifications held meanwhile.
    func finishVibration() {
        isVibrating = false
        if reportsPlaybackEnd { world?.notify(from: self, attribute: GATT.playHaptic, value: Data([0])) }
        let held = heldNotifications
        heldNotifications = []
        for (attribute, value) in held { world?.notify(from: self, attribute: attribute, value: value) }
    }

    private func report(_ kind: InputEventRecord.Kind, state: Bool, legacyBit: UInt8) {
        if isLegacy {
            var flags = eventState ?? 0
            if state { flags |= legacyBit } else { flags &= ~legacyBit }
            eventState = flags
            send(Data([flags]), from: GATT.event)
        } else {
            sequence &+= 1
            uptime &+= 10
            send(InputEventRecord(kind: kind, state: state, sequence: sequence, edgeTime: uptime, bootID: bootID).data(),
                 from: GATT.inputEvents)
        }
    }

    private func pulse(_ kind: InputEventRecord.Kind, legacyBit: UInt8) {
        if isLegacy {
            // Set, notified, then cleared without a notification.
            send(Data([(eventState ?? 0) | legacyBit]), from: GATT.event)
            if eventState == nil { eventState = 0 }
        } else {
            sequence &+= 1
            uptime &+= 10
            send(InputEventRecord(kind: kind, state: true, sequence: sequence, edgeTime: uptime, bootID: bootID).data(),
                 from: GATT.inputEvents)
        }
    }

    /// A Button record of this remote (protocol 2.2), for injected notifications.
    func buttonRecord(_ pressed: Bool, sequence: UInt8) -> Data {
        InputEventRecord(kind: .button, state: pressed, sequence: sequence, bootID: bootID).data()
    }

    private func startVibration() {
        isVibrating = true
        if finishesVibrationsAutomatically {
            Task { @MainActor [weak self] in self?.finishVibration() }
        }
    }

    /// The error a write gets from the remote itself (protocol 2.2: `0x80` busy during a vibration).
    func refusal(of attribute: UUID) -> XRCError? {
        guard case .v22 = firmware, rejectsHapticsWhileVibrating, isVibrating,
              [GATT.freeHaptic, GATT.hapticSequence, GATT.playHaptic].contains(attribute) else { return nil }
        return .busy
    }

    /// Called by the central for every accepted write.
    func received(_ data: Data, on attribute: UUID) {
        switch attribute {
        case GATT.freeHaptic:
            hapticCommands.append(.vibration(FreeHapticCodec.decode(data).map { .init(level: $0.level, milliseconds: $0.milliseconds) }))
            startVibration()
        case GATT.hapticSequence:
            hapticCommands.append(.sequence(data))
            // Firmware 2.1.x copies the bytes written over the previous ones.
            var bytes = [UInt8](storedSequence)
            for (index, byte) in data.prefix(8).enumerated() { bytes[index] = byte }
            storedSequence = Data(bytes)
        case GATT.playHaptic where data.first == 0x01:
            hapticCommands.append(.play)
            playedSequences.append(storedSequence)
            startVibration()
        case GATT.screenText:
            screenTextWrites.append(data)
        case GATT.screenImage:
            imageWrites.append(data)
            if data.isEmpty {
                imageOffset = 0
            } else if imageOffset + data.count <= imageBuffer.count {
                for (index, byte) in data.enumerated() { imageBuffer[imageOffset + index] = byte }
                imageOffset += data.count
                if imageOffset >= imageBuffer.count {
                    drawnImages.append(Data(imageBuffer))
                    imageOffset = 0
                }
            } else {
                imageOffset = 0
            }
        default:
            break
        }
    }

    /// Notifies an arbitrary attribute (maintenance tests). Held while a 2.1.x vibration plays.
    func send(_ value: Data, from attribute: UUID) {
        if isVibrating, attribute == GATT.event {
            heldNotifications.append((attribute, value))
            return
        }
        world?.notify(from: self, attribute: attribute, value: value)
    }

    func leaveRange() {
        isInRange = false
        world?.remoteLeft(self)
    }

    func returnToRange() {
        isInRange = true
        world?.remoteReturned(self)
    }
}

/// The radio environment shared by every simulated central (one per simulated app or ``XRCRemote``).
@MainActor
final class SimulatedWorld {
    private(set) var remotes: [UUID: SimulatedRemote] = [:]
    private(set) var centrals: [WeakCentral] = []
    /// The time of the world: notifications are stamped with it, tap windows and event ages use it.
    let clock = ManualClock()
    var availability: XRCAvailability = .poweredOn

    struct WeakCentral { weak var central: SimulatedCentral? }

    @discardableResult
    func add(_ name: String, firmware: SimulatedFirmware = .v22(), id: UUID = UUID()) -> SimulatedRemote {
        let remote = SimulatedRemote(id: id, name: name, firmware: firmware)
        remote.world = self
        remotes[remote.id] = remote
        return remote
    }

    func makeCentral() -> SimulatedCentral {
        let central = SimulatedCentral(world: self)
        centrals.append(WeakCentral(central: central))
        return central
    }

    private var liveCentrals: [SimulatedCentral] { centrals.compactMap(\.central) }

    func setAvailability(_ value: XRCAvailability) {
        availability = value
        for central in liveCentrals { central.availabilityChanged(value) }
    }

    func notify(from remote: SimulatedRemote, attribute: UUID, value: Data) {
        for central in liveCentrals { central.remoteNotified(remote, attribute: attribute, value: value) }
    }

    func remoteLeft(_ remote: SimulatedRemote) {
        for central in liveCentrals { central.remoteLeft(remote) }
    }

    func remoteReturned(_ remote: SimulatedRemote) {
        for central in liveCentrals { central.remoteReturned(remote) }
    }

    /// Lets delivered events and the engine's tasks run.
    func settle(_ rounds: Int = 40) async {
        for _ in 0..<rounds { await Task.yield() }
    }
}

/// ``XRCCentral`` backed by ``SimulatedWorld``. Like Core Bluetooth: events arrive asynchronously,
/// a connection request waits as long as the remote is away, and cancelling a live connection reports a
/// disconnection.
@MainActor
final class SimulatedCentral: XRCCentral {
    var onEvent: (@MainActor (XRCCentralEvent) -> Void)?
    private let world: SimulatedWorld

    private(set) var activateCount = 0
    private(set) var isScanning = false
    private(set) var connectRequests: [UUID] = []
    private(set) var pendingConnections: Set<UUID> = []
    private(set) var connected: Set<UUID> = []
    private(set) var notifying: [UUID: Set<UUID>] = [:]
    private(set) var writes: [(id: UUID, attribute: UUID, data: Data)] = []
    /// Notification changes that reached the remote (requests for the current state aren't sent).
    private(set) var notificationRequests: [(id: UUID, attribute: UUID, enabled: Bool)] = []
    /// Highest number of simultaneous connections seen.
    private(set) var maximumConnections = 0
    private var isActive = false

    init(world: SimulatedWorld) {
        self.world = world
    }

    private func deliver(_ event: XRCCentralEvent) {
        Task { @MainActor [weak self] in self?.onEvent?(event) }
    }

    /// Delivers a raw event, as if Core Bluetooth had reported it (late, duplicated, foreign…).
    func inject(_ event: XRCCentralEvent) { deliver(event) }

    func activate() {
        activateCount += 1
        isActive = true
        deliver(.availabilityChanged(world.availability))
    }

    func startScan() {
        isScanning = true
        advertise()
    }

    func stopScan() { isScanning = false }

    /// Delivers one advertisement per remote in range, while scanning.
    func advertise(buttonHeld: Set<UUID> = []) {
        guard isScanning, world.availability == .poweredOn else { return }
        for remote in world.remotes.values where remote.isInRange {
            deliver(.discovered(id: remote.id, name: remote.name, isButtonHeld: buttonHeld.contains(remote.id),
                                signalStrength: remote.signalStrength))
        }
    }

    func connect(_ id: UUID) {
        guard isActive, world.availability == .poweredOn else { return }
        connectRequests.append(id)
        guard !connected.contains(id) else { return }
        pendingConnections.insert(id)
        if let remote = world.remotes[id], remote.isInRange { complete(remote) }
    }

    private func complete(_ remote: SimulatedRemote) {
        pendingConnections.remove(remote.id)
        connected.insert(remote.id)
        maximumConnections = max(maximumConnections, connected.count)
        deliver(.connected(id: remote.id, attributes: remote.attributes))
    }

    func cancelConnection(_ id: UUID) {
        pendingConnections.remove(id)
        if connected.remove(id) != nil {
            notifying[id] = nil
            world.remotes[id]?.connectionEnded(cancelledByApp: true)
            deliver(.disconnected(id: id))
        }
    }

    func maximumWriteLength(on id: UUID) -> Int {
        world.remotes[id]?.maximumWriteLength ?? 20
    }

    func read(_ attribute: UUID, on id: UUID) async throws(XRCError) -> Data {
        let remote = try live(id)
        await Task.yield()
        guard connected.contains(id) else { throw .notConnected }
        if remote.failingReads > 0 {
            remote.failingReads -= 1
            throw .communicationFailed("simulated")
        }
        guard let value = remote.value(of: attribute) else { throw .communicationFailed("attribute not found") }
        if attribute == GATT.inputState || attribute == GATT.event, let hook = remote.afterInputStateRead {
            remote.afterInputStateRead = nil
            hook()
            // Like Core Bluetooth, the read response goes back through the main queue, after what is
            // already queued there.
            await Task.yield()
        }
        return value
    }

    func write(_ data: Data, to attribute: UUID, on id: UUID) async throws(XRCError) {
        let remote = try live(id)
        guard remote.attributes.contains(attribute) else { throw .communicationFailed("attribute not found") }
        await Task.yield()
        if remote.holdsWrites.contains(attribute) {
            await remote.hold()
            _ = try live(id)
        }
        if let error = remote.nextWriteError {
            remote.nextWriteError = nil
            throw error
        }
        if let error = remote.writeErrors[attribute] { throw error }
        if let error = remote.refusal(of: attribute) { throw error }
        writes.append((id, attribute, data))
        remote.received(data, on: attribute)
        remote.afterWrite?(attribute)
        if remote.notifiesBeforeWriteReturns { await Task.yield() }
    }

    func setNotifications(_ enabled: Bool, for attribute: UUID, on id: UUID) async throws(XRCError) {
        _ = try live(id)
        // Like Core Bluetooth's central: nothing to do if the state is already the requested one.
        if (notifying[id]?.contains(attribute) == true) == enabled { return }
        let remote = try live(id)
        await Task.yield()
        guard connected.contains(id) else { throw .notConnected }
        if let error = remote.notificationErrors[attribute] { throw error }
        notificationRequests.append((id, attribute, enabled))
        if enabled { notifying[id, default: []].insert(attribute) } else { notifying[id]?.remove(attribute) }
    }

    private func live(_ id: UUID) throws(XRCError) -> SimulatedRemote {
        guard connected.contains(id), let remote = world.remotes[id] else { throw .notConnected }
        return remote
    }

    // MARK: World events

    func availabilityChanged(_ value: XRCAvailability) {
        guard isActive else { return }
        if value != .poweredOn {
            // Like Core Bluetooth: connections are dropped without disconnection callbacks.
            connected = []
            pendingConnections = []
            notifying = [:]
        }
        deliver(.availabilityChanged(value))
    }

    func remoteNotified(_ remote: SimulatedRemote, attribute: UUID, value: Data) {
        guard connected.contains(remote.id), notifying[remote.id]?.contains(attribute) == true else { return }
        deliver(.valueUpdated(id: remote.id, attribute: attribute, value: value, receivedAt: world.clock.now))
    }

    func remoteLeft(_ remote: SimulatedRemote) {
        if connected.remove(remote.id) != nil {
            remote.connectionEnded()
            notifying[remote.id] = nil
            // Supervision timeout: the connection request is not renewed automatically.
            deliver(.disconnected(id: remote.id))
        }
    }

    func remoteReturned(_ remote: SimulatedRemote) {
        if pendingConnections.contains(remote.id) { complete(remote) }
    }
}

@MainActor
final class SimulatedPicker: XRCPicker {
    var onKnownRemotes: (@MainActor ([XRCRemoteIdentity]) -> Void)?
    var onRemoval: (@MainActor (UUID) -> Void)?
    /// What the next `pick()` returns.
    var nextResult: Result<XRCRemoteIdentity, XRCError> = .failure(.selectionCancelled)
    /// Remotes the system lists for this app at activation.
    var known: [XRCRemoteIdentity] = []
    private(set) var activateCount = 0
    private(set) var removed: [UUID] = []

    func activate() {
        activateCount += 1
        let known = known
        Task { @MainActor [weak self] in self?.onKnownRemotes?(known) }
    }

    func pick() async throws(XRCError) -> XRCRemoteIdentity {
        await Task.yield()
        return try nextResult.get()
    }

    func remove(_ id: UUID) async {
        removed.append(id)
    }

    /// The user removes the remote in Settings.
    func removeInSettings(_ id: UUID) { onRemoval?(id) }
}

@MainActor
final class MemoryStore: XRCSelectionStore {
    var selection: XRCRemoteIdentity?
    init(_ selection: XRCRemoteIdentity? = nil) { self.selection = selection }
}

/// A remote under test with its doubles.
@MainActor
struct Harness {
    let world: SimulatedWorld
    let central: SimulatedCentral
    let picker: SimulatedPicker
    let store: MemoryStore
    let remote: XRCRemote

    init(world: SimulatedWorld = SimulatedWorld(), mode: XRCSelectionMode = .coreBluetooth,
         store: MemoryStore = MemoryStore()) {
        self.world = world
        self.central = world.makeCentral()
        self.picker = SimulatedPicker()
        self.store = store
        self.remote = XRCRemote(
            configuration: XRCConfiguration(),
            resolvedMode: mode,
            backend: XRCBackend(central: central, picker: mode == .accessorySetupKit ? picker : nil, store: store,
                                clock: world.clock))
        remote.connectingGracePeriod = .milliseconds(50)
    }

    func settle(_ rounds: Int = 40) async { await world.settle(rounds) }

    /// Moves the world's clock forward, then lets the engine run.
    func advance(_ duration: Duration) async {
        world.clock.advance(by: duration)
        await settle()
    }

    /// Selects `simulated` in Core Bluetooth mode and waits for the connection.
    func select(_ simulated: SimulatedRemote) async throws {
        try await remote.select(XRCNearbyRemote(id: simulated.id, name: simulated.name, isButtonHeld: false,
                                                signalStrength: simulated.signalStrength))
        await settle()
        // Swift Testing runs tests concurrently on the main actor: the connection may need more turns. A
        // remote that can't connect leaves this bounded wait in the same state.
        for _ in 0..<20 where remote.connectionState != .connected { await settle() }
    }
}

extension XRCRemoteIdentity {
    init(_ remote: SimulatedRemote) { self.init(id: remote.id, name: remote.name) }
}

/// Collects the events of one stream in the background.
@MainActor
final class EventRecorder {
    /// The events received, in order.
    private(set) var received: [XRCEvent] = []
    /// Their kinds.
    var events: [XRCEvent.Kind] { received.map(\.kind) }
    private(set) var finished = false
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<XRCEvent>) {
        task = Task { @MainActor [weak self] in
            for await event in stream { self?.received.append(event) }
            self?.finished = true
        }
    }

    func cancel() { task?.cancel() }
}

extension XRCRemote {
    /// Starts `waitUntilConnected` in a task; the task returns the error, or nil on success.
    func waitTask(timeout: Duration) -> Task<XRCError?, Never> {
        Task { @MainActor in
            do throws(XRCError) { try await self.waitUntilConnected(timeout: timeout); return nil } catch { return error }
        }
    }
}
