import Foundation
@testable import XRCKit
@testable import XRCKitTesting

// The engine tests run on XRCKitTesting's simulator, under the names they were written with.
typealias SimulatedWorld = XRCSimulator
typealias SimulatedRemote = XRCVirtualRemote
typealias SimulatedFirmware = XRCVirtualFirmware
typealias ManualClock = XRCVirtualClock

/// A remote under test with its doubles.
@MainActor
struct Harness {
    let world: SimulatedWorld
    let central: SimulatedCentral
    let picker: SimulatedPicker
    let store: MemoryStore
    let remote: XRCRemote

    /// `connectsAutomatically` is off by default: these engine tests call `start()` themselves.
    init(world: SimulatedWorld = SimulatedWorld(), mode: XRCSelectionMode = .coreBluetooth,
         store: MemoryStore = MemoryStore(), connectsAutomatically: Bool = false) {
        self.world = world
        self.central = world.makeCentral()
        self.picker = SimulatedPicker()
        picker.restrict(to: central)
        self.store = store
        var configuration = XRCConfiguration()
        configuration.connectsAutomatically = connectsAutomatically
        self.remote = XRCRemote(
            configuration: configuration,
            resolvedMode: mode,
            backend: XRCBackend(central: central, picker: mode == .accessorySetupKit ? picker : nil, store: store,
                                clock: world.clock))
        remote.connectingGracePeriod = .milliseconds(50)
    }

    func settle(_ rounds: Int = 40) async { await world.settle(rounds) }

    /// Runs `operation` while the simulator moves time forward (see ``XRCSimulator/run(timeLimit:_:)``).
    func run<T: Sendable>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        try await world.run(operation)
    }

    /// Moves the world's clock forward, then lets the engine run.
    func advance(_ duration: Duration) async {
        await world.advance(by: duration)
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
    @MainActor init(_ remote: SimulatedRemote) { self.init(id: remote.id, name: remote.name) }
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
