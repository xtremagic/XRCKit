import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

/// AccessorySetupKit refuses to show its picker (ASErrorDomain 550) while a Bluetooth manager holding the
/// permission granted at the system prompt is active: the case of an app that used Core Bluetooth before
/// AccessorySetupKit. The simulated picker refuses in the same case (`SimulatedPicker.restrict(to:)`).
@MainActor
@Suite("System picker and Bluetooth")
struct PickerBluetoothTests {
    /// An AccessorySetupKit app with `selected` remembered.
    private func harness(_ world: SimulatedWorld, selected: SimulatedRemote? = nil, globalPermission: Bool = true,
                         disconnectedOnRequest: Bool = false, connectsAutomatically: Bool = false) -> Harness {
        let store = MemoryStore(selected.map(XRCRemoteIdentity.init), disconnectedOnRequest: disconnectedOnRequest)
        let h = Harness(world: world, mode: .accessorySetupKit, store: store,
                        connectsAutomatically: connectsAutomatically)
        h.central.holdsGlobalPermission = globalPermission
        // The system still lists the remembered remote for this app.
        h.picker.known = selected.map { [XRCRemoteIdentity($0)] } ?? []
        return h
    }

    /// Starts `select()` with a picker that stays open until `close(with:)`.
    private func open(_ h: Harness) async -> Task<Result<XRCRemoteIdentity, XRCError>, Never> {
        h.picker.staysOpen = true
        let task = Task { () -> Result<XRCRemoteIdentity, XRCError> in
            do throws(XRCError) { return .success(try await h.remote.select()) } catch { return .failure(error) }
        }
        await h.settle()
        return task
    }

    /// The selected remote, connected.
    private func connected(_ h: Harness) async {
        h.remote.start()
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
    }

    /// At most one manager in use, never two: every activation but the current one was released.
    private func expectOneManager(_ h: Harness, active: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(h.central.isActive == active, sourceLocation: sourceLocation)
        #expect(h.central.activateCount == h.central.deactivateCount + (active ? 1 : 0), sourceLocation: sourceLocation)
    }

    @Test("First choice without a remembered remote: Bluetooth is used only after the picker")
    func firstChoice() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, globalPermission: false)
        let task = await open(h)
        #expect(h.picker.isOpen)
        #expect(h.picker.activateCount == 1)
        #expect(h.central.activateCount == 0)
        #expect(h.remote.availability == .notStarted)
        h.picker.close(with: .success(XRCRemoteIdentity(a)))
        let chosen = try await task.value.get()
        await h.settle()
        #expect(chosen.id == a.id)
        #expect(h.remote.connectionState == .connected)
        expectOneManager(h, active: true)
    }

    @Test("First choice with the inherited Bluetooth permission: the picker opens")
    func firstChoiceWithGlobalPermission() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world)
        h.picker.nextResult = .success(XRCRemoteIdentity(a))
        try await h.remote.select()
        await h.settle()
        #expect(h.picker.refusedCount == 0)
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.selection?.id == a.id)
        expectOneManager(h, active: true)
    }

    @Test("XRCKit 0.3.0 scenario: a remote was connected, the app holds the permission, the picker still opens")
    func noActiveManagerWhenThePickerOpens() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        #expect(h.remote.connectionState == .connected)
        var managerActiveAtPick: Bool?
        h.picker.isRestricted = { [central = h.central] in
            managerActiveAtPick = central.isActive
            return central.isActive && central.holdsGlobalPermission
        }
        h.picker.nextResult = .failure(.selectionCancelled)
        await #expect(throws: XRCError.selectionCancelled) { try await h.remote.select() }
        #expect(managerActiveAtPick == false)
        #expect(h.picker.refusedCount == 0)
    }

    @Test("Changing remote during a connection: the old one is released while the picker is open, the new one connects")
    func changeWhileConnected() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = harness(world, selected: a)
        await connected(h)
        let task = await open(h)
        #expect(h.picker.refusedCount == 0)
        expectOneManager(h, active: false)
        #expect(!a.isConnected)
        #expect(h.remote.lastDisconnection?.reason == .requested)
        #expect(h.remote.connectionState == .connecting)
        #expect(h.remote.availability == .notStarted)
        #expect(h.remote.selection?.id == a.id)
        h.picker.close(with: .success(XRCRemoteIdentity(b)))
        _ = try await task.value.get()
        await h.settle()
        #expect(h.remote.selection?.id == b.id)
        #expect(h.store.selection?.id == b.id)
        #expect(h.remote.connectionState == .connected)
        #expect(b.isConnected)
        #expect(!a.isConnected)
        expectOneManager(h, active: true)
    }

    @Test("Without the inherited permission the connection stays up while the picker is open, as in 0.3.0")
    func scopedPermissionKeepsTheConnection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a, globalPermission: false)
        await connected(h)
        let task = await open(h)
        #expect(h.central.deactivateCount == 0)
        #expect(a.isConnected)
        #expect(h.remote.connectionState == .connected)
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        expectOneManager(h, active: true)
    }

    @Test("Cancel with the old remote connected: it is connected again")
    func cancelReconnects() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        let task = await open(h)
        #expect(!a.isConnected)
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.selection?.id == a.id)
        #expect(a.isConnected)
        expectOneManager(h, active: true)
    }

    @Test("Cancel with the old remote disconnected on request: it stays disconnected, Bluetooth stays off")
    func cancelKeepsDisconnection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        h.remote.disconnect()
        await h.settle()
        let requests = h.central.connectRequests.count
        let task = await open(h)
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(h.store.isDisconnectedOnRequest)
        #expect(h.central.connectRequests.count == requests)
        #expect(!a.isConnected)
        // Not recreated: the app doesn't need Bluetooth now.
        expectOneManager(h, active: false)
    }

    @Test("Cancel without a remembered remote: still no selection, no Bluetooth")
    func cancelWithoutSelection() async {
        let world = SimulatedWorld()
        world.add("XRC-0001")
        let h = harness(world)
        h.picker.nextResult = .failure(.selectionCancelled)
        await #expect(throws: XRCError.selectionCancelled) { try await h.remote.select() }
        await h.settle()
        #expect(h.remote.selection == nil)
        #expect(h.remote.connectionState == .noSelection)
        #expect(h.central.activateCount == 0)
    }

    @Test("Picker setup failure: the error is reported and the old remote is connected again")
    func pickerFailure() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        h.picker.nextResult = .failure(.selectionFailed)
        await #expect(throws: XRCError.selectionFailed) { try await h.remote.select() }
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.selection?.id == a.id)
        expectOneManager(h, active: true)
    }

    @Test("Picker refused by the system (550): selectionFailed, state restored, a new attempt succeeds")
    func refusedThenRetried() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = harness(world, selected: a)
        await connected(h)
        // Refused for another reason than a Bluetooth manager (for example an app in the background).
        h.picker.isRestricted = { true }
        await #expect(throws: XRCError.selectionFailed) { try await h.remote.select() }
        #expect(h.picker.refusedCount == 1)
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.selection?.id == a.id)
        h.picker.restrict(to: h.central)
        h.picker.nextResult = .success(XRCRemoteIdentity(b))
        try await h.remote.select()
        await h.settle()
        #expect(h.picker.refusedCount == 1)
        #expect(h.remote.selection?.id == b.id)
        #expect(h.remote.connectionState == .connected)
        expectOneManager(h, active: true)
    }

    @Test("A second select() while the picker is open is refused")
    func secondSelectIsBusy() async {
        let world = SimulatedWorld()
        world.add("XRC-0001")
        let h = harness(world)
        let task = await open(h)
        await #expect(throws: XRCError.busy) { try await h.remote.select() }
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        #expect(h.picker.pickCount == 1)
    }

    @Test("A new choice after the remote was removed in Settings")
    func selectAfterRemoval() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = harness(world, selected: a)
        await connected(h)
        h.picker.removeInSettings(a.id)
        await h.settle()
        #expect(h.remote.connectionState == .noSelection)
        h.picker.nextResult = .success(XRCRemoteIdentity(b))
        try await h.remote.select()
        await h.settle()
        #expect(h.remote.selection?.id == b.id)
        #expect(h.remote.connectionState == .connected)
        #expect(!a.isConnected)
        expectOneManager(h, active: true)
    }

    @Test("Paused while the picker is open: the chosen remote waits for resume()")
    func pausedThenChosen() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = harness(world, selected: a)
        await connected(h)
        let task = await open(h)
        h.remote.pause()
        h.picker.close(with: .success(XRCRemoteIdentity(b)))
        _ = try await task.value.get()
        await h.settle()
        #expect(h.remote.selection?.id == b.id)
        #expect(h.remote.connectionState == .idle)
        #expect(!b.isConnected)
        #expect(!h.central.connectRequests.contains(b.id))
        expectOneManager(h, active: false)
        h.remote.resume()
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        #expect(b.isConnected)
        expectOneManager(h, active: true)
    }

    @Test("Paused while the picker is open, then cancelled: nothing reconnects until resume()")
    func pausedThenCancelled() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        let task = await open(h)
        h.remote.pause()
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(!a.isConnected)
        expectOneManager(h, active: false)
        h.remote.resume()
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        expectOneManager(h, active: true)
    }

    @Test("Paused and resumed while the picker is open: the old remote reconnects after a cancel")
    func pausedAndResumedMeanwhile() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        let task = await open(h)
        h.remote.pause()
        h.remote.resume()
        await h.settle()
        // Resumed, but Bluetooth stays released while the picker is open.
        expectOneManager(h, active: false)
        #expect(h.remote.connectionState == .connecting)
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        expectOneManager(h, active: true)
    }

    @Test("Late events of the released manager change nothing")
    func lateEventsIgnored() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        let task = await open(h)
        h.central.inject(.connected(id: a.id, attributes: a.attributes))
        h.central.inject(.availabilityChanged(.poweredOff))
        h.central.inject(.disconnected(id: a.id))
        h.central.inject(.connectionFailed(id: a.id))
        await h.settle()
        #expect(h.remote.link == nil)
        #expect(h.remote.availability == .notStarted)
        #expect(h.remote.connectionState == .connecting)
        let requests = h.central.connectRequests.count
        #expect(!h.central.isActive)
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.connectRequests.count == requests + 1)
        #expect(h.central.maximumConnections == 1)
        expectOneManager(h, active: true)
    }

    @Test("start() while the picker is open waits for it to close before using Bluetooth")
    func startWaitsForThePicker() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        let task = await open(h)
        h.remote.start()
        await h.settle()
        #expect(h.central.activateCount == 0)
        #expect(h.remote.connectionState == .connecting)
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        #expect(h.picker.refusedCount == 0)
        expectOneManager(h, active: true)
    }

    @Test("An automatic connection started at creation is released for the picker, then resumes")
    func automaticConnectionAndPicker() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a, connectsAutomatically: true)
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        let task = await open(h)
        #expect(h.picker.refusedCount == 0)
        expectOneManager(h, active: false)
        h.picker.close(with: .failure(.selectionCancelled))
        #expect(await task.value.failure == .selectionCancelled)
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        expectOneManager(h, active: true)
    }

    @Test("A remote disconnected on request isn't connected by a cancelled picker, even with automatic connection")
    func noUnwantedReconnection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a, disconnectedOnRequest: true, connectsAutomatically: true)
        h.picker.nextResult = .failure(.selectionCancelled)
        await #expect(throws: XRCError.selectionCancelled) { try await h.remote.select() }
        await h.settle(80)
        #expect(h.central.connectRequests.isEmpty)
        #expect(h.remote.connectionState == .idle)
        #expect(h.central.activateCount == 0)
    }

    @Test("Repeated pickers never leave two managers in use")
    func repeatedPickers() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = harness(world, selected: a)
        await connected(h)
        for _ in 0..<3 {
            let task = await open(h)
            expectOneManager(h, active: false)
            h.picker.close(with: .failure(.selectionCancelled))
            _ = await task.value
            await h.settle()
            for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
            expectOneManager(h, active: true)
        }
        #expect(h.picker.refusedCount == 0)
        #expect(h.central.maximumConnections == 1)
        #expect(h.remote.connectionState == .connected)
    }

    @Test("Core Bluetooth mode: the inherited permission changes nothing")
    func coreBluetoothModeUnchanged() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        h.central.holdsGlobalPermission = true
        _ = h.remote.nearbyRemotes()
        await h.settle()
        try await h.select(a)
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.deactivateCount == 0)
        #expect(h.central.activateCount == 1)
    }

    @Test("A simulator's app chooses a remote through the picker")
    func simulatorWiring() async throws {
        let simulator = XRCSimulator()
        let a = simulator.addRemote()
        var configuration = XRCConfiguration()
        configuration.selectionMode = .accessorySetupKit
        configuration.connectsAutomatically = false
        let remote = simulator.makeRemote(configuration: configuration)
        let identity = try await remote.select()
        #expect(identity.id == a.id)
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
