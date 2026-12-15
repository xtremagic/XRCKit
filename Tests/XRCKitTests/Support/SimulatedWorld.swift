import Foundation
@testable import XRCKit

// Internal test doubles: a simulated radio environment with any number of remotes, a Bluetooth central,
// a system picker and a selection store. Not a public testing product.

/// Firmware behaviour of a simulated remote.
enum SimulatedFirmware {
    /// Public protocol: Capabilities, Button, Vibration, Identify and Device Information.
    case modern(version: String = "2.2.0", major: UInt8 = 2, minor: UInt8 = 2, features: UInt32 = 0b111)
    /// No public protocol attributes (firmware before 2.2). `extra` lists other attributes it has.
    case legacy(extra: Set<UUID> = [])
}

@MainActor
final class SimulatedRemote {
    let id: UUID
    let name: String
    var firmware: SimulatedFirmware
    var isInRange = true
    var signalStrength = -60
    private(set) var isButtonPressed = false
    private(set) var sequence: UInt8 = 0
    /// Error returned by the next write (then cleared).
    var nextWriteError: XRCError?
    /// Number of upcoming reads that fail.
    var failingReads = 0
    /// Called after the Button value has been read for a central, before the read completes.
    var afterButtonRead: (() -> Void)?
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
        switch firmware {
        case .modern:
            extraAttributes.union([XRCProtocol.capabilities, XRCProtocol.button, XRCProtocol.vibration,
                                   XRCProtocol.identify, XRCProtocol.firmwareRevision])
        case .legacy(let extra):
            extraAttributes.union(extra)
        }
    }

    func value(of attribute: UUID) -> Data? {
        switch (firmware, attribute) {
        case (.modern(_, let major, let minor, let features), XRCProtocol.capabilities):
            Data([major, minor, UInt8(features & 0xFF), UInt8(features >> 8 & 0xFF),
                  UInt8(features >> 16 & 0xFF), UInt8(features >> 24)])
        case (.modern(let version, _, _, _), XRCProtocol.firmwareRevision):
            Data(version.utf8)
        case (.modern, XRCProtocol.button):
            ButtonReport(isPressed: isButtonPressed, sequence: sequence).data
        default:
            extraValues[attribute]
        }
    }

    /// Physical press: the firmware increments its sequence number and notifies subscribed centrals.
    func press() { setButton(true) }
    func release() { setButton(false) }

    func setButton(_ pressed: Bool) {
        guard pressed != isButtonPressed else { return }
        isButtonPressed = pressed
        sequence &+= 1
        world?.notify(from: self, attribute: XRCProtocol.button, value: ButtonReport(isPressed: pressed, sequence: sequence).data)
    }

    /// Notifies an arbitrary attribute (maintenance tests).
    func send(_ value: Data, from attribute: UUID) {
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
    var availability: XRCAvailability = .poweredOn

    struct WeakCentral { weak var central: SimulatedCentral? }

    @discardableResult
    func add(_ name: String, firmware: SimulatedFirmware = .modern(), id: UUID = UUID()) -> SimulatedRemote {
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
            deliver(.disconnected(id: id))
        }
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
        if attribute == XRCProtocol.button, let hook = remote.afterButtonRead {
            remote.afterButtonRead = nil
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
        if let error = remote.nextWriteError {
            remote.nextWriteError = nil
            throw error
        }
        writes.append((id, attribute, data))
    }

    func setNotifications(_ enabled: Bool, for attribute: UUID, on id: UUID) async throws(XRCError) {
        _ = try live(id)
        await Task.yield()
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
        deliver(.valueUpdated(id: remote.id, attribute: attribute, value: value, receivedAt: .now))
    }

    func remoteLeft(_ remote: SimulatedRemote) {
        if connected.remove(remote.id) != nil {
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
            backend: XRCBackend(central: central, picker: mode == .accessorySetupKit ? picker : nil, store: store))
        remote.connectingGracePeriod = .milliseconds(50)
    }

    func settle(_ rounds: Int = 40) async { await world.settle(rounds) }

    /// Selects `simulated` in Core Bluetooth mode and waits for the connection.
    func select(_ simulated: SimulatedRemote) async throws {
        try await remote.select(XRCNearbyRemote(id: simulated.id, name: simulated.name, isButtonHeld: false,
                                                signalStrength: simulated.signalStrength))
        await settle()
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
