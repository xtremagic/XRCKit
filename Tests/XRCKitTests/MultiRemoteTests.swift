import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@MainActor
@Suite("Several remotes and disconnections")
struct MultiRemoteTests {
    @Test("Two XRCRemote instances, two remotes: separate selections, events and commands")
    func twoRemotes() async throws {
        let world = SimulatedWorld()
        let left = world.add("XRC-L")
        let right = world.add("XRC-R", firmware: .legacy212)
        world.add("XRC-X")   // a third remote nearby, never used
        let first = Harness(world: world)
        let second = Harness(world: world)
        try await first.select(left)
        try await second.select(right)
        let firstEvents = EventRecorder(first.remote.events())
        let secondEvents = EventRecorder(second.remote.events())
        await first.settle()
        left.press()
        right.tap()
        await first.settle()
        await first.advance(.milliseconds(355))   // the end of the tap window, plus the timer grace
        #expect(firstEvents.events == [.buttonPressed])
        #expect(secondEvents.events == [.tap])
        try await first.remote.vibrate()
        try await second.remote.vibrate(.short)
        #expect(first.central.writes.map(\.id) == [left.id])
        #expect(second.central.writes.map(\.id) == [right.id])
        #expect(first.store.selection?.id == left.id)
        #expect(second.store.selection?.id == right.id)
        // Each connects only to its own remote.
        #expect(Set(first.central.connectRequests) == [left.id])
        #expect(Set(second.central.connectRequests) == [right.id])
    }

    @Test("One remote leaving doesn't affect the other")
    func independentLinks() async throws {
        let world = SimulatedWorld()
        let left = world.add("XRC-L")
        let right = world.add("XRC-R")
        let first = Harness(world: world)
        let second = Harness(world: world)
        try await first.select(left)
        try await second.select(right)
        left.leaveRange()
        await first.settle()
        #expect(first.remote.connectionState == .waitingForRemote)
        #expect(second.remote.connectionState == .connected)
        try await second.remote.vibrate()
        await #expect(throws: XRCError.notConnected) { try await first.remote.vibrate() }
    }

    @Test("lastDisconnection records why each connection ended")
    func disconnectionReasons() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        #expect(h.remote.lastDisconnection == nil)
        try await h.select(a)
        a.leaveRange()
        await h.settle()
        #expect(h.remote.lastDisconnection?.reason == .connectionLost)
        a.returnToRange()
        await h.settle()
        world.setAvailability(.poweredOff)
        await h.settle()
        #expect(h.remote.lastDisconnection?.reason == .bluetoothUnavailable)
        world.setAvailability(.poweredOn)
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        h.remote.disconnect()
        await h.settle()
        #expect(h.remote.lastDisconnection?.reason == .requested)
        // No connection was established: nothing new is recorded.
        let before = h.remote.lastDisconnection
        h.remote.disconnect()
        #expect(h.remote.lastDisconnection == before)
    }

    @Test("A connection dropped after a failed preparation is recorded as such, then retried")
    func preparationFailure() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.failingReads = 1
        let h = Harness(world: world)
        try await h.select(a)
        await h.settle()
        #expect(h.remote.lastDisconnection?.reason == .preparationFailed)
        #expect(h.remote.connectionState == .connected)
    }

    @Test("A remote and its streams are released when no longer referenced")
    func noLeak() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy212)
        a.finishesVibrationsAutomatically = true
        var h: Harness? = Harness(world: world)
        try await h!.select(a)
        let stream = h!.remote.events()
        let reader = Task { var n = 0; for await _ in stream { n += 1 }; return n }
        try await world.run { [weak remote = h!.remote] in try await remote?.identify() }
        weak let remote = h?.remote
        h = nil
        await world.settle()
        #expect(remote == nil)
        let watchdog = Task { try await Task.sleep(for: .seconds(5)); reader.cancel() }
        #expect(await reader.value == 0)
        watchdog.cancel()
    }
}
