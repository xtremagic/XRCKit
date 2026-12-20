import Foundation
import Observation
import XRCKit

/// A virtual Bluetooth environment: remotes that exist only in memory, and `XRCRemote` objects that talk
/// to them through XRCKit's real engine.
///
/// Everything an app does with a remote works the same with a simulator: selection, connection, events,
/// tap arbitration, commands, screen transfers, motion, disconnections and reconnections all run XRCKit's
/// own code. Only Core Bluetooth is replaced, by a model of the remote's firmware: no radio, no Bluetooth
/// permission, nothing leaves the process.
///
/// ```swift
/// let simulator = XRCSimulator()
/// let virtualRemote = simulator.addRemote()
/// let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
///
/// virtualRemote.click()
/// ```
///
/// Each simulator is independent: create one per test. Nothing is shared between simulators, and none
/// touches a real remote.
@MainActor
@Observable
public final class XRCSimulator {
    /// How time passes in the simulation.
    public enum Timing: Hashable, Sendable {
        /// Time moves only with ``advance(by:)``: deterministic tests, no real waiting. The default.
        case manual
        /// Time is the device's: for interactive use, SwiftUI previews and demos.
        case realTime
    }

    /// What the system picker does when an app in AccessorySetupKit mode calls `XRCRemote.select()`.
    public enum PickerResponse: Hashable, Sendable {
        /// The user picks the first remote within reach, or cancels if there is none.
        case firstInRange
        /// The user picks this remote. A remote this simulator doesn't have can't be picked: the selection
        /// fails with `XRCError.selectionFailed`.
        case remote(UUID)
        /// The user closes the picker.
        case cancel
    }

    public let timing: Timing
    /// The clock of a simulator with ``Timing/manual`` timing; `nil` in real time.
    public let virtualClock: XRCVirtualClock?
    /// The virtual remotes, in the order they were added.
    public private(set) var remotes: [XRCVirtualRemote] = []
    /// The state of the device's Bluetooth. Change it to simulate Bluetooth turned off, unauthorized or
    /// unsupported: connections drop without a disconnection callback, as with Core Bluetooth.
    public var availability: XRCAvailability = .poweredOn {
        didSet {
            guard availability != oldValue else { return }
            for central in liveCentrals { central.availabilityChanged(availability) }
        }
    }
    /// What the system picker does (AccessorySetupKit mode). Default: ``PickerResponse/firstInRange``.
    public var pickerResponse: PickerResponse = .firstInRange

    @ObservationIgnored private var centrals: [WeakCentral] = []
    @ObservationIgnored private var stores: [String: MemoryStore] = [:]
    @ObservationIgnored let timeSource: any EventClock

    private struct WeakCentral { weak var central: SimulatedCentral? }

    /// Creates an empty environment, with Bluetooth on.
    public init(timing: Timing = .manual) {
        self.timing = timing
        switch timing {
        case .manual:
            let clock = XRCVirtualClock()
            virtualClock = clock
            timeSource = clock
        case .realTime:
            virtualClock = nil
            timeSource = SystemEventClock()
        }
    }

    /// The current instant on the simulation's clock.
    public var now: ContinuousClock.Instant { timeSource.now }

    // MARK: Remotes

    /// Adds a virtual remote, turned on and within reach.
    @discardableResult
    public func addRemote(name: String = "XRC", firmware: XRCVirtualFirmware = .v2_1_2, id: UUID = UUID()) -> XRCVirtualRemote {
        let remote = XRCVirtualRemote(id: id, name: name, firmware: firmware)
        remote.world = self
        remotes.append(remote)
        for central in liveCentrals { central.remoteReturned(remote) }
        return remote
    }

    /// Removes a virtual remote, as if it had been taken far away for good.
    public func removeRemote(_ remote: XRCVirtualRemote) {
        remote.powerOff()
        remotes.removeAll { $0 === remote }
    }

    /// The virtual remote with this identifier.
    public func remote(_ id: UUID) -> XRCVirtualRemote? {
        remotes.first { $0.id == id }
    }

    // MARK: Apps

    /// Creates an `XRCRemote` that works in this environment.
    ///
    /// The selection mode is resolved as on a device: `XRCSelectionMode.automatic` uses AccessorySetupKit
    /// when the app's Info.plist declares it. The selection is remembered per
    /// `XRCConfiguration.selectionKey` inside this simulator, as an app's preferences would be: creating
    /// a new `XRCRemote` with the same key is like relaunching the app: with
    /// `XRCConfiguration.connectsAutomatically`, it connects to the remembered remote by itself. Virtual
    /// remotes keep their state meanwhile (their screen, their image buffer), as real ones do.
    public func makeRemote(configuration: XRCConfiguration = XRCConfiguration()) -> XRCRemote {
        let mode = XRCRemote.resolve(configuration.selectionMode, infoDictionary: Bundle.main.infoDictionary)
        let central = makeCentral()
        central.advertisesPeriodically = true
        let picker = SimulatedPicker()
        picker.chooser = { [weak self] in self?.pickerResult() ?? .failure(.selectionCancelled) }
        picker.restrict(to: central)
        let store = store(for: configuration.selectionKey)
        return XRCRemote(configuration: configuration, resolvedMode: mode,
                         backend: XRCBackend(central: central, picker: mode == .accessorySetupKit ? picker : nil,
                                             store: store, clock: timeSource))
    }

    /// Creates an `XRCRemote` in Core Bluetooth mode, selects `virtualRemote` and waits for the
    /// connection.
    ///
    /// - Throws: `XRCError.notConnected` if the remote can't be reached (out of reach, turned off,
    ///   refusing connections, Bluetooth unavailable), or the error of the selection.
    public func makeRemote(connectedTo virtualRemote: XRCVirtualRemote,
                           configuration: XRCConfiguration = XRCConfiguration()) async throws(XRCError) -> XRCRemote {
        var configuration = configuration
        configuration.selectionMode = .coreBluetooth
        let remote = makeRemote(configuration: configuration)
        try await connect(remote, to: virtualRemote)
        return remote
    }

    /// Selects `virtualRemote` on `remote` (Core Bluetooth mode) and waits for the connection.
    ///
    /// With ``Timing/manual`` timing the wait doesn't advance the clock: a remote that can't be reached
    /// fails at once with `XRCError.notConnected`. In real time it waits up to `timeout`.
    public func connect(_ remote: XRCRemote, to virtualRemote: XRCVirtualRemote,
                        timeout: Duration = .seconds(5)) async throws(XRCError) {
        try await remote.select(virtualRemote.nearbyRemote)
        switch timing {
        case .manual:
            await settle()
            for _ in 0..<50 where remote.connectionState != .connected { await settle() }
            guard remote.connectionState == .connected else { throw .notConnected }
        case .realTime:
            try await remote.waitUntilConnected(timeout: timeout)
        }
    }

    /// Forgets the selections remembered for every `XRCConfiguration.selectionKey`, as if the apps had
    /// been deleted.
    public func forgetSelections() {
        for store in stores.values { store.selection = nil }
    }

    /// Forgets the history of every virtual remote (``XRCVirtualRemote/clearHistory()``) and the
    /// connection requests, writes and subscriptions the simulator logged. Nothing about the current state
    /// changes: remotes, connections, subscriptions, selections, the clock and the work in progress stay.
    public func clearHistory() {
        for remote in remotes { remote.clearHistory() }
        for central in liveCentrals { central.clearHistory() }
    }

    // MARK: Time

    /// Lets the work already started run: delivered notifications, connection steps, engine tasks. It
    /// doesn't move the clock.
    public func settle() async {
        await settle(40)
    }

    package func settle(_ rounds: Int) async {
        for _ in 0..<rounds { await Task.yield() }
    }

    /// Moves time forward by `duration`.
    ///
    /// With ``Timing/manual`` timing the clock jumps from one deadline to the next (a tap window, a
    /// timeout, a playback's end, a motion reading…), wakes one waiting task at a time, the earliest first
    /// (the first to wait, among equal deadlines), and lets its work run before going on: what would take
    /// seconds takes no real time, and happens in the same order every run. In real time it waits.
    public func advance(by duration: Duration) async {
        guard let clock = virtualClock else {
            try? await Task.sleep(for: duration)
            return
        }
        let target = clock.now + duration
        await settle()
        var steps = 0
        while steps < 1_000_000, clock.wakeNext(upTo: target) {
            await settle()
            steps += 1
        }
        clock.advance(to: target)
        await settle()
    }

    /// Runs `operation`, moving time forward whenever it waits on the simulation's clock, and returns its
    /// result.
    ///
    /// Use it for calls that take time on a remote, such as `XRCRemote.identify()` or
    /// `XRCRemote.waitUntilConnected(timeout:)`: with ``Timing/manual`` timing they would otherwise wait
    /// for an ``advance(by:)`` that never comes. Time jumps to the next deadline only once the work in
    /// progress has settled, so the order of events is the same as in real time. In real time, it only
    /// runs `operation`.
    ///
    /// An operation that waits for something time doesn't bring, such as an event nobody sends, would let
    /// time run forever while a remote streams motion: after `timeLimit` of virtual time the operation is
    /// cancelled and `run` throws `XRCError.timedOut`.
    public func run<T: Sendable>(timeLimit: Duration = .seconds(60),
                                 _ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        guard let clock = virtualClock else { return try await operation() }
        let progress = Progress()
        let limit = clock.now + timeLimit
        let task = Task { @MainActor in
            defer { progress.isDone = true }
            return try await operation()
        }
        let driver = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.settle()
                // Never move time once the operation has returned.
                if Task.isCancelled || progress.isDone { return }
                if let next = clock.nextDeadline {
                    guard next <= limit else {
                        progress.timedOut = true
                        task.cancel()
                        return
                    }
                    _ = clock.wakeNext(upTo: next)
                } else {
                    // Waiting for something other than time: don't spin.
                    try? await Task.sleep(for: .milliseconds(1))
                }
            }
        }
        defer { driver.cancel() }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        if progress.timedOut { throw XRCError.timedOut }
        return try result.get()
    }

    @MainActor private final class Progress {
        var isDone = false
        var timedOut = false
    }

    // MARK: Engine tests (package)

    package var clock: XRCVirtualClock { virtualClock! }

    /// Adds a remote for engine tests: protocol 2.2 by default, playbacks ending only on request.
    @discardableResult
    package func add(_ name: String, firmware: XRCVirtualFirmware = .v22(), id: UUID = UUID()) -> XRCVirtualRemote {
        let remote = addRemote(name: name, firmware: firmware, id: id)
        remote.playbackEnd = .manually
        return remote
    }

    package func makeCentral() -> SimulatedCentral {
        let central = SimulatedCentral(world: self)
        centrals.append(WeakCentral(central: central))
        return central
    }

    package func setAvailability(_ value: XRCAvailability) { availability = value }

    package func store(for key: String?) -> MemoryStore {
        if let store = stores[key ?? ""] { return store }
        let store = MemoryStore()
        stores[key ?? ""] = store
        return store
    }

    // MARK: Internal

    private var liveCentrals: [SimulatedCentral] {
        centrals.removeAll { $0.central == nil }
        return centrals.compactMap(\.central)
    }

    private func pickerResult() -> Result<XRCRemoteIdentity, XRCError> {
        let chosen: XRCVirtualRemote?
        switch pickerResponse {
        case .cancel: chosen = nil
        case .firstInRange: chosen = remotes.first { $0.isInRange && $0.isPoweredOn }
        case .remote(let id):
            guard let picked = remote(id) else { return .failure(.selectionFailed) }
            chosen = picked
        }
        guard let chosen else { return .failure(.selectionCancelled) }
        return .success(XRCRemoteIdentity(id: chosen.id, name: chosen.name))
    }

    func isSubscribed(_ remote: XRCVirtualRemote, to attribute: UUID) -> Bool {
        liveCentrals.contains { $0.isNotifying(attribute, on: remote.id) }
    }

    func notify(from remote: XRCVirtualRemote, attribute: UUID, value: Data) {
        for central in liveCentrals { central.remoteNotified(remote, attribute: attribute, value: value) }
    }

    func remoteLeft(_ remote: XRCVirtualRemote) {
        for central in liveCentrals { central.remoteLeft(remote) }
    }

    func remoteReturned(_ remote: XRCVirtualRemote) {
        for central in liveCentrals { central.remoteReturned(remote) }
    }
}

extension XRCVirtualRemote {
    /// The remote as `XRCRemote.nearbyRemotes()` would list it, for `XRCRemote.select(_:)`.
    public var nearbyRemote: XRCNearbyRemote {
        XRCNearbyRemote(id: id, name: name, isButtonHeld: advertisesButtonHeld, signalStrength: signalStrength)
    }

    /// Protocol 2.2 marks the advertisement while the button is held (feature bit 11); firmware 2.1.x
    /// doesn't.
    var advertisesButtonHeld: Bool {
        guard let features = firmware.features else { return false }
        return features & (1 << 11) != 0 && isButtonPressed
    }
}

/// `XRCCentral` backed by an ``XRCSimulator``. Like Core Bluetooth: events arrive asynchronously, a
/// connection request waits as long as the remote is away, cancelling a live connection reports a
/// disconnection, and an operation without an answer fails after 10 seconds and drops the connection.
@MainActor
package final class SimulatedCentral: XRCCentral {
    package var onEvent: (@MainActor (XRCCentralEvent) -> Void)?
    private let world: XRCSimulator

    package private(set) var activateCount = 0
    package private(set) var deactivateCount = 0
    /// Whether Bluetooth is in use: between `activate()` and `deactivate()`.
    package private(set) var isActive = false
    /// Like `CBManager.authorization == .allowedAlways`: the app holds the permission granted at the
    /// system prompt (an app that used Core Bluetooth before AccessorySetupKit).
    package var holdsGlobalPermission = false
    package private(set) var isScanning = false
    package private(set) var connectRequests: [UUID] = []
    package private(set) var pendingConnections: Set<UUID> = []
    package private(set) var connected: Set<UUID> = []
    package private(set) var notifying: [UUID: Set<UUID>] = [:]
    package private(set) var writes: [(id: UUID, attribute: UUID, data: Data)] = []
    /// Notification changes that reached the remote (requests for the current state aren't sent).
    package private(set) var notificationRequests: [(id: UUID, attribute: UUID, enabled: Bool)] = []
    /// Highest number of simultaneous connections seen.
    package private(set) var maximumConnections = 0
    /// Advertisements are repeated every second while scanning (apps); engine tests send them by hand.
    var advertisesPeriodically = false
    /// Incremented by `deactivate()`: what the released manager had queued is never delivered.
    private var generation = 0
    private var scanTask: Task<Void, Never>?
    private var pendingResponses: [UUID: [PendingResponse]] = [:]

    /// Released with its remote: the advertising loop stops instead of waiting on the clock.
    isolated deinit {
        scanTask?.cancel()
    }

    /// The answer to an operation, which may come late, never, or be cut by a disconnection.
    private final class PendingResponse {
        var continuation: CheckedContinuation<Result<Void, XRCError>, Never>?
        func finish(_ result: Result<Void, XRCError>) {
            continuation?.resume(returning: result)
            continuation = nil
        }
    }

    /// Core Bluetooth's operation timeout in XRCKit (`CoreBluetoothCentral.operationTimeout`).
    static let operationTimeout: Duration = .seconds(10)

    init(world: XRCSimulator) {
        self.world = world
    }

    private func deliver(_ event: XRCCentralEvent) {
        let generation = generation
        Task { @MainActor [weak self] in
            guard let self, self.generation == generation else { return }
            self.onEvent?(event)
        }
    }

    /// Delivers a raw event, as if Core Bluetooth had reported it (late, duplicated, foreign…), even after
    /// `deactivate()`.
    package func inject(_ event: XRCCentralEvent) {
        Task { @MainActor [weak self] in self?.onEvent?(event) }
    }

    package func activate() {
        activateCount += 1
        isActive = true
        deliver(.availabilityChanged(world.availability))
    }

    /// Like releasing Core Bluetooth's manager: connections end without a disconnection event (the remotes
    /// see their link end), pending operations fail, and nothing queued is delivered.
    package func deactivate() {
        guard isActive else { return }
        deactivateCount += 1
        isActive = false
        generation += 1
        stopScan()
        for id in connected {
            endOperations(on: id)
            world.remote(id)?.connectionEnded(cancelledByApp: true)
        }
        connected = []
        pendingConnections = []
        notifying = [:]
    }

    package func startScan() {
        isScanning = true
        advertise()
        guard advertisesPeriodically, scanTask == nil else { return }
        let clock = world.timeSource
        scanTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await clock.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.isScanning else { return }
                self.advertise()
            }
        }
    }

    package func stopScan() {
        isScanning = false
        scanTask?.cancel()
        scanTask = nil
    }

    /// Delivers one advertisement per remote in range, while scanning.
    package func advertise(buttonHeld: Set<UUID> = []) {
        guard isScanning, world.availability == .poweredOn else { return }
        for remote in world.remotes where remote.isInRange && remote.isPoweredOn {
            advertise(remote, buttonHeld: buttonHeld.contains(remote.id))
        }
    }

    private func advertise(_ remote: XRCVirtualRemote, buttonHeld: Bool = false) {
        deliver(.discovered(id: remote.id, name: remote.name, isButtonHeld: buttonHeld || remote.advertisesButtonHeld,
                            signalStrength: remote.signalStrength))
    }

    package func connect(_ id: UUID) {
        guard isActive, world.availability == .poweredOn else { return }
        connectRequests.append(id)
        guard !connected.contains(id) else { return }
        pendingConnections.insert(id)
        if let remote = world.remote(id), remote.isInRange, remote.isPoweredOn { complete(remote) }
    }

    private func complete(_ remote: XRCVirtualRemote) {
        pendingConnections.remove(remote.id)
        if remote.faults.refusesConnections {
            deliver(.connectionFailed(id: remote.id))
            return
        }
        connected.insert(remote.id)
        remote.connectionStarted()
        maximumConnections = max(maximumConnections, connected.count)
        deliver(.connected(id: remote.id, attributes: remote.attributes))
    }

    package func cancelConnection(_ id: UUID) {
        pendingConnections.remove(id)
        if connected.remove(id) != nil {
            endOperations(on: id)
            notifying[id] = nil
            world.remote(id)?.connectionEnded(cancelledByApp: true)
            deliver(.disconnected(id: id))
        }
    }

    package func maximumWriteLength(on id: UUID) -> Int {
        world.remote(id)?.maximumWriteLength ?? 20
    }

    package func read(_ attribute: UUID, on id: UUID) async throws(XRCError) -> Data {
        let remote = try live(id)
        await Task.yield()
        guard connected.contains(id) else { throw .notConnected }
        if remote.failingReads > 0 {
            remote.failingReads -= 1
            throw .communicationFailed("simulated")
        }
        guard let value = remote.value(of: attribute) else { throw .communicationFailed("attribute not found") }
        if attribute == FirmwareAttribute.inputState || attribute == FirmwareAttribute.event, let hook = remote.afterInputStateRead {
            remote.afterInputStateRead = nil
            hook()
            // Like Core Bluetooth, the read response goes back through the main queue, after what is
            // already queued there.
            await Task.yield()
        }
        return value
    }

    package func write(_ data: Data, to attribute: UUID, on id: UUID) async throws(XRCError) {
        let remote = try live(id)
        guard remote.attributes.contains(attribute) else { throw .communicationFailed("attribute not found") }
        await Task.yield()
        if remote.holdsWrites.contains(attribute) {
            await remote.hold()
            _ = try live(id)
        }
        _ = try live(id)
        if let error = remote.nextWriteError {
            remote.nextWriteError = nil
            remote.recordRefusal(of: attribute, error: error)
            throw error
        }
        if let error = remote.writeErrors[attribute] ?? remote.refusal(of: attribute, data: data) {
            remote.recordRefusal(of: attribute, error: error)
            throw error
        }
        writes.append((id, attribute, data))
        if writes.count > 1000 { writes.removeFirst() }
        remote.received(data, on: attribute)
        remote.afterWrite?(attribute)
        let unanswered = remote.faults.withholdsWriteResponses || (data.isEmpty && remote.faults.ignoresEmptyWrites)
        if unanswered || remote.faults.writeResponseDelay > .zero {
            let delay = unanswered ? nil : remote.faults.writeResponseDelay
            try await response(on: id, after: delay)
        }
        if remote.notifiesBeforeWriteReturns { await Task.yield() }
    }

    /// Waits for a late answer; without one within the operation timeout, fails with `XRCError.timedOut`
    /// and drops the connection, like XRCKit's Core Bluetooth layer.
    private func response(on id: UUID, after delay: Duration?) async throws(XRCError) {
        let pending = PendingResponse()
        pendingResponses[id, default: []].append(pending)
        let clock = world.timeSource
        let timeout = Self.operationTimeout
        let answeredAfter = delay.flatMap { $0 < timeout ? $0 : nil }
        let timer = Task { [weak self, weak pending] in
            do { try await clock.sleep(for: answeredAfter ?? timeout) } catch { return }
            guard let pending, pending.continuation != nil else { return }
            if answeredAfter != nil {
                pending.finish(.success(()))
            } else {
                pending.finish(.failure(.timedOut))
                self?.cancelConnection(id)
            }
        }
        let result = await withCheckedContinuation { pending.continuation = $0 }
        timer.cancel()
        pendingResponses[id]?.removeAll { $0 === pending }
        try result.get()
    }

    private func endOperations(on id: UUID) {
        let pending = pendingResponses.removeValue(forKey: id) ?? []
        for operation in pending { operation.finish(.failure(.notConnected)) }
        world.remote(id)?.releaseHeldWrites()
    }

    package func setNotifications(_ enabled: Bool, for attribute: UUID, on id: UUID) async throws(XRCError) {
        _ = try live(id)
        // Like Core Bluetooth's central: nothing to do if the state is already the requested one.
        if (notifying[id]?.contains(attribute) == true) == enabled { return }
        let remote = try live(id)
        await Task.yield()
        guard connected.contains(id) else { throw .notConnected }
        if let error = remote.notificationErrors[attribute] { throw error }
        notificationRequests.append((id, attribute, enabled))
        if notificationRequests.count > 1000 { notificationRequests.removeFirst() }
        if enabled { notifying[id, default: []].insert(attribute) } else { notifying[id]?.remove(attribute) }
        remote.subscriptionChanged(attribute)
    }

    private func live(_ id: UUID) throws(XRCError) -> XRCVirtualRemote {
        guard connected.contains(id), let remote = world.remote(id) else { throw .notConnected }
        return remote
    }

    /// Forgets the logged requests; the connections and subscriptions themselves stay.
    func clearHistory() {
        connectRequests = []
        writes = []
        notificationRequests = []
    }

    package func notificationChanges(_ attribute: UUID, enabled: Bool) -> Int {
        notificationRequests.filter { $0.attribute == attribute && $0.enabled == enabled }.count
    }

    package func isNotifying(_ attribute: UUID, on id: UUID) -> Bool {
        notifying[id]?.contains(attribute) == true
    }

    // MARK: World events

    func availabilityChanged(_ value: XRCAvailability) {
        guard isActive else { return }
        if value != .poweredOn {
            // Like Core Bluetooth: connections are dropped without disconnection callbacks. The remote sees
            // the link end.
            for id in connected {
                endOperations(on: id)
                world.remote(id)?.connectionEnded()
            }
            connected = []
            pendingConnections = []
            notifying = [:]
        }
        deliver(.availabilityChanged(value))
    }

    func remoteNotified(_ remote: XRCVirtualRemote, attribute: UUID, value: Data) {
        guard connected.contains(remote.id), notifying[remote.id]?.contains(attribute) == true else { return }
        let delay = remote.faults.notificationDelay
        guard delay > .zero else {
            deliver(.valueUpdated(id: remote.id, attribute: attribute, value: value, receivedAt: world.timeSource.now))
            return
        }
        let clock = world.timeSource
        let id = remote.id
        Task { [weak self] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self, self.connected.contains(id) else { return }
            self.onEvent?(.valueUpdated(id: id, attribute: attribute, value: value, receivedAt: clock.now))
        }
    }

    func remoteLeft(_ remote: XRCVirtualRemote) {
        if connected.remove(remote.id) != nil {
            endOperations(on: remote.id)
            remote.connectionEnded()
            notifying[remote.id] = nil
            // Supervision timeout: the connection request is not renewed automatically.
            deliver(.disconnected(id: remote.id))
        }
    }

    func remoteReturned(_ remote: XRCVirtualRemote) {
        if pendingConnections.contains(remote.id) { complete(remote) }
        if isScanning, world.availability == .poweredOn { advertise(remote) }
    }
}

/// The system picker (AccessorySetupKit), simulated.
@MainActor
package final class SimulatedPicker: XRCPicker {
    package var onKnownRemotes: (@MainActor ([XRCRemoteIdentity]) -> Void)?
    package var onRemoval: (@MainActor (UUID) -> Void)?
    /// What the next `pick()` returns, unless `chooser` is set.
    package var nextResult: Result<XRCRemoteIdentity, XRCError> = .failure(.selectionCancelled)
    var chooser: (@MainActor () -> Result<XRCRemoteIdentity, XRCError>)?
    /// Remotes the system lists for this app at activation.
    package var known: [XRCRemoteIdentity] = []
    package private(set) var activateCount = 0
    package private(set) var removed: [UUID] = []
    /// Times `pick()` was called, and times the system refused to show the picker.
    package private(set) var pickCount = 0
    package private(set) var refusedCount = 0
    /// Like AccessorySetupKit, which refuses to show its picker (ASErrorDomain 550) while a Bluetooth manager
    /// holding the global permission is active: true refuses the picker. Wired to the central by the
    /// simulator.
    package var isRestricted: (@MainActor () -> Bool)?
    /// The error a refused picker reports, through `pick()`.
    package var refusal: XRCError = .selectionFailed
    /// True: `pick()` waits for `close(with:)`, as a picker the user hasn't closed yet.
    package var staysOpen = false
    package var isOpen: Bool { open != nil }
    private var open: CheckedContinuation<Result<XRCRemoteIdentity, XRCError>, Never>?

    package init() {}

    package func activate() {
        activateCount += 1
        let known = known
        Task { @MainActor [weak self] in self?.onKnownRemotes?(known) }
    }

    package func pick() async throws(XRCError) -> XRCRemoteIdentity {
        await Task.yield()
        pickCount += 1
        if isRestricted?() == true {
            refusedCount += 1
            throw refusal
        }
        if staysOpen {
            let result = await withCheckedContinuation { open = $0 }
            return try result.get()
        }
        return try (chooser?() ?? nextResult).get()
    }

    /// Closes a picker kept open (`staysOpen`) with `result`, or what it would have returned.
    package func close(with result: Result<XRCRemoteIdentity, XRCError>? = nil) {
        guard let open else { return }
        self.open = nil
        open.resume(returning: result ?? chooser?() ?? nextResult)
    }

    /// Wires `isRestricted` to `central`, as the system would.
    package func restrict(to central: SimulatedCentral) {
        isRestricted = { [weak central] in
            guard let central else { return false }
            return central.isActive && central.holdsGlobalPermission
        }
    }

    package func remove(_ id: UUID) async {
        removed.append(id)
    }

    /// The user removes the remote in Settings.
    package func removeInSettings(_ id: UUID) { onRemoval?(id) }
}

/// The app's remembered selection, in memory.
@MainActor
package final class MemoryStore: XRCSelectionStore {
    package var selection: XRCRemoteIdentity? {
        didSet { if selection?.id != oldValue?.id { disconnectedOnRequest = false } }
    }
    private var disconnectedOnRequest = false
    package var isDisconnectedOnRequest: Bool {
        get { selection != nil && disconnectedOnRequest }
        set { disconnectedOnRequest = selection != nil && newValue }
    }
    package init(_ selection: XRCRemoteIdentity? = nil, disconnectedOnRequest: Bool = false) {
        self.selection = selection
        self.disconnectedOnRequest = selection != nil && disconnectedOnRequest
    }
}
