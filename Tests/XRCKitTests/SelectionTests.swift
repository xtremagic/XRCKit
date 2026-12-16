import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@MainActor
@Suite("Discovery and selection")
struct SelectionTests {
    @Test("Nearby remotes: strongest first, button marker, no connection")
    func nearbyRemotes() async throws {
        let world = SimulatedWorld()
        let far = world.add("XRC-FAR1")
        far.signalStrength = -85
        let near = world.add("XRC-NEAR")
        near.signalStrength = -40
        let mid = world.add("XRC-MID1")
        mid.signalStrength = -60
        let h = Harness(world: world)
        var iterator = h.remote.nearbyRemotes().makeAsyncIterator()
        await h.settle()
        h.central.advertise(buttonHeld: [mid.id])
        await h.settle()
        var list: [XRCNearbyRemote] = []
        while list.count < 3, let next = await iterator.next() { list = next }
        #expect(list.map(\.name) == ["XRC-NEAR", "XRC-MID1", "XRC-FAR1"])
        #expect(list.first { $0.id == mid.id }?.isButtonHeld == true)
        #expect(list.first { $0.id == near.id }?.isButtonHeld == false)
        #expect(h.central.isScanning)
        #expect(h.central.connectRequests.isEmpty)
        #expect(h.remote.connectionState == .noSelection)
    }

    @Test("No remote nearby: the list stays empty and nothing connects")
    func noRemoteNearby() async {
        let h = Harness()
        let stream = h.remote.nearbyRemotes()
        let task = Task { var count = 0; for await _ in stream { count += 1 }; return count }
        await h.settle()
        #expect(h.central.isScanning)
        task.cancel()
        let count = await task.value
        await h.settle()
        #expect(count == 0)
        #expect(!h.central.isScanning)
        #expect(h.central.connectRequests.isEmpty)
    }

    @Test("Selecting a remote connects to it only, stops scanning and remembers it")
    func firstSelection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = Harness(world: world)
        _ = h.remote.nearbyRemotes()
        await h.settle()
        try await h.select(b)
        #expect(!h.central.isScanning)
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.selection == XRCRemoteIdentity(b))
        #expect(h.store.selection == XRCRemoteIdentity(b))
        #expect(Set(h.central.connectRequests) == [b.id])
        #expect(!h.central.connected.contains(a.id))
    }

    @Test("A new nearby stream ends the previous one")
    func secondNearbyStreamEndsFirst() async {
        let world = SimulatedWorld()
        world.add("XRC-0001")
        let h = Harness(world: world)
        let first = h.remote.nearbyRemotes()
        let task = Task { for await _ in first {}; return true }
        await h.settle()
        let second = h.remote.nearbyRemotes()
        #expect(await task.value)
        #expect(h.central.isScanning)
        // Dropping a stream ends its scan.
        _ = consume second
        await h.settle()
        #expect(!h.central.isScanning)
    }

    @Test("AccessorySetupKit: the chosen remote is connected and remembered")
    func systemPickerSelection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        world.add("XRC-0002")
        let h = Harness(world: world, mode: .accessorySetupKit)
        h.picker.nextResult = .success(XRCRemoteIdentity(a))
        let chosen = try await h.remote.select()
        await h.settle()
        #expect(chosen.id == a.id)
        #expect(h.remote.connectionState == .connected)
        #expect(h.store.selection?.id == a.id)
        #expect(h.central.connectRequests == [a.id])
    }

    @Test("Closing the picker keeps the current selection")
    func pickerCancelled() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, mode: .accessorySetupKit)
        h.picker.nextResult = .success(XRCRemoteIdentity(a))
        try await h.remote.select()
        await h.settle()
        h.picker.nextResult = .failure(.selectionCancelled)
        await #expect(throws: XRCError.selectionCancelled) { try await h.remote.select() }
        await h.settle()
        #expect(h.remote.selection?.id == a.id)
        #expect(h.remote.connectionState == .connected)
    }

    @Test("Each mode refuses the other mode's methods")
    func wrongSelectionMode() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let cb = Harness(world: world)
        await #expect(throws: XRCError.wrongSelectionMode) { try await cb.remote.select() }
        let ask = Harness(world: world, mode: .accessorySetupKit)
        let nearby = XRCNearbyRemote(id: a.id, name: a.name, isButtonHeld: false, signalStrength: -50)
        await #expect(throws: XRCError.wrongSelectionMode) { try await ask.remote.select(nearby) }
        var iterator = ask.remote.nearbyRemotes().makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(ask.central.activateCount == 0)
    }

    @Test("The remembered remote is unavailable: wait for it, never connect to another")
    func rememberedRemoteUnavailable() async {
        let world = SimulatedWorld()
        let chosen = world.add("XRC-0001")
        chosen.isInRange = false
        let other = world.add("XRC-0002")
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(chosen)))
        #expect(h.remote.connectionState == .idle)
        h.remote.start()
        await h.settle()
        await h.advance(.milliseconds(80))
        #expect(h.remote.connectionState == .waitingForRemote)
        #expect(Set(h.central.connectRequests) == [chosen.id])
        #expect(!h.central.connected.contains(other.id))
        chosen.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    @Test("Changing remote releases the previous one")
    func changingRemote() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = Harness(world: world)
        try await h.select(a)
        try await h.select(b)
        #expect(h.central.connected == [b.id])
        #expect(h.remote.selection?.id == b.id)
        // The old remote's disconnection doesn't trigger a reconnection to it.
        await h.settle()
        #expect(!h.central.pendingConnections.contains(a.id))
        #expect(h.central.connectRequests.filter { $0 == a.id }.count == 1)
    }

    @Test("Forget disconnects, clears the memory and never reconnects")
    func forget() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        try await h.select(a)
        h.remote.forget()
        await h.settle()
        #expect(h.remote.selection == nil)
        #expect(h.store.selection == nil)
        #expect(h.remote.connectionState == .noSelection)
        #expect(h.central.connected.isEmpty)
        a.leaveRange()
        a.returnToRange()
        h.remote.start()
        await h.settle()
        #expect(h.central.connected.isEmpty)
        #expect(h.central.connectRequests == [a.id])
    }

    @Test("AccessorySetupKit: forget removes the accessory")
    func forgetRemovesAccessory() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, mode: .accessorySetupKit)
        h.picker.nextResult = .success(XRCRemoteIdentity(a))
        try await h.remote.select()
        h.remote.forget()
        await h.settle()
        #expect(h.picker.removed == [a.id])
    }

    @Test("AccessorySetupKit: a remote removed in Settings is forgotten")
    func removedInSettings() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, mode: .accessorySetupKit)
        h.picker.nextResult = .success(XRCRemoteIdentity(a))
        try await h.remote.select()
        await h.settle()
        h.picker.removeInSettings(a.id)
        await h.settle()
        #expect(h.remote.selection == nil)
        #expect(h.central.connected.isEmpty)
    }

    @Test("AccessorySetupKit: a remembered remote no longer listed by the system is forgotten")
    func rememberedButNoLongerListed() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, mode: .accessorySetupKit, store: MemoryStore(XRCRemoteIdentity(a)))
        h.picker.known = []
        h.remote.start()
        await h.settle()
        #expect(h.remote.selection == nil)
        #expect(h.central.connected.isEmpty)
    }

    @Test("A connection to a remote that isn't selected is refused")
    func foreignConnectionRefused() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let h = Harness(world: world)
        try await h.select(a)
        // For example a connection restored by the system.
        h.central.connect(b.id)
        await h.settle()
        #expect(h.central.connected == [a.id])
        #expect(h.remote.selection?.id == a.id)
    }

    @Test("Two remote objects in one app each use only their own remote")
    func twoRemoteObjects() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let first = Harness(world: world)
        let second = Harness(world: world)
        first.remote.start(); second.remote.start()
        try await first.select(a)
        try await second.select(b)
        let firstEvents = EventRecorder(first.remote.events())
        let secondEvents = EventRecorder(second.remote.events())
        await world.settle()
        a.press()
        await world.settle()
        #expect(firstEvents.events == [.buttonPressed])
        #expect(secondEvents.events.isEmpty)
        try await second.remote.vibrate()
        #expect(second.central.writes.allSatisfy { $0.id == b.id })
        #expect(first.central.writes.isEmpty)
    }
}
