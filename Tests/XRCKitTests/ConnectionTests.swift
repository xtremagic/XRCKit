import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@MainActor
@Suite("Connection, disconnection and reconnection")
struct ConnectionTests {
    @Test("Voluntary disconnection: no reconnection until start")
    func voluntaryDisconnection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        try await h.select(a)
        h.remote.disconnect()
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(h.central.connected.isEmpty)
        #expect(h.remote.selection?.id == a.id)
        // The remote keeps advertising and comes and goes: XRCKit stays disconnected.
        a.leaveRange()
        a.returnToRange()
        await h.advance(.milliseconds(30))
        #expect(h.central.connected.isEmpty)
        #expect(h.central.connectRequests.count == 1)
        h.remote.start()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    @Test("Involuntary disconnection (out of range): wait, then reconnect to the same remote")
    func outOfRange() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let other = world.add("XRC-0002")
        let h = Harness(world: world)
        try await h.select(a)
        a.leaveRange()
        await h.settle()
        #expect(h.remote.connectionState == .waitingForRemote)
        #expect(h.central.pendingConnections == [a.id])
        #expect(!h.central.connected.contains(other.id))
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.maximumConnections == 1)
    }

    @Test("Rapid connect and disconnect cycles end in a consistent state")
    func rapidCycles() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        try await h.select(a)
        let recorder = EventRecorder(h.remote.events())
        for i in 0..<25 {
            h.remote.disconnect()
            if i.isMultiple(of: 3) { await Task.yield() }
            h.remote.start()
            if i.isMultiple(of: 2) { await Task.yield() }
        }
        await h.settle()
        try await h.remote.waitUntilConnected(timeout: .seconds(1))
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.connected == [a.id])
        #expect(h.central.maximumConnections == 1)
        #expect(recorder.events.isEmpty)
        // Ends disconnected when the last call is disconnect.
        for _ in 0..<10 { h.remote.start(); h.remote.disconnect() }
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(h.central.connected.isEmpty)
    }

    @Test("Rapid selection changes keep only the last remote connected")
    func rapidSelectionChanges() async throws {
        let world = SimulatedWorld()
        let remotes = (1...4).map { world.add("XRC-000\($0)") }
        let h = Harness(world: world)
        for _ in 0..<5 {
            for remote in remotes {
                try await h.remote.select(XRCNearbyRemote(id: remote.id, name: remote.name, isButtonHeld: false, signalStrength: -50))
            }
        }
        await h.settle()
        #expect(h.central.connected == [remotes[3].id])
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.selection?.id == remotes[3].id)
    }

    @Test("Calling start again while waiting changes nothing")
    func startAgainWhileWaiting() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        try await h.select(a)
        a.leaveRange()
        await h.settle()
        let requests = h.central.connectRequests.count
        h.remote.start()
        h.remote.start()
        await h.settle()
        #expect(h.remote.connectionState == .waitingForRemote)
        #expect(h.central.connectRequests.count == requests)
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    @Test("waitUntilConnected returns once connected")
    func waitSucceeds() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.isInRange = false
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        h.remote.start()
        let wait = h.remote.waitTask(timeout: .seconds(2))
        await h.settle()
        a.returnToRange()
        #expect(await wait.value == nil)
        #expect(h.remote.connectionState == .connected)
    }

    @Test("waitUntilConnected errors")
    func waitErrors() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.isInRange = false
        let empty = Harness(world: world)
        await #expect(throws: XRCError.noSelection) { try await empty.remote.waitUntilConnected(timeout: .seconds(1)) }
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        await #expect(throws: XRCError.notConnected) { try await h.remote.waitUntilConnected(timeout: .seconds(1)) }
        h.remote.start()
        await #expect(throws: XRCError.timedOut) { try await h.run { try await h.remote.waitUntilConnected(timeout: .milliseconds(30)) } }
    }

    @Test("Cancelling the waiting task ends the wait")
    func waitCancelled() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.isInRange = false
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        h.remote.start()
        let remote = h.remote
        let task = Task { () async -> XRCError? in
            do throws(XRCError) { try await remote.waitUntilConnected(timeout: .seconds(30)); return nil }
            catch { return error }
        }
        await h.settle()
        task.cancel()
        #expect(await task.value == .cancelled)
    }

    @Test("A pending wait fails on disconnect and on forget")
    func waitEndedByDisconnect() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.isInRange = false
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        h.remote.start()
        let first = h.remote.waitTask(timeout: .seconds(5))
        await h.settle()
        h.remote.disconnect()
        #expect(await first.value == .notConnected)
        h.remote.start()
        let second = h.remote.waitTask(timeout: .seconds(5))
        await h.settle()
        h.remote.forget()
        #expect(await second.value == .noSelection)
    }

    @Test("A communication error while preparing the connection is retried")
    func preparationErrorRetried() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.failingReads = 1
        let h = Harness(world: world)
        try await h.select(a)
        try await h.remote.waitUntilConnected(timeout: .seconds(3))
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.connectRequests.count >= 2)
    }

    @Test("The connection state goes through connecting, then waiting if it takes long")
    func connectingThenWaiting() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.isInRange = false
        let h = Harness(world: world)
        h.remote.start()
        await h.settle()
        try await h.remote.select(XRCNearbyRemote(id: a.id, name: a.name, isButtonHeld: false, signalStrength: -50))
        #expect(h.remote.connectionState == .connecting)
        await h.advance(.milliseconds(49))
        #expect(h.remote.connectionState == .connecting)
        await h.advance(.milliseconds(1))
        #expect(h.remote.connectionState == .waitingForRemote)
    }
}
