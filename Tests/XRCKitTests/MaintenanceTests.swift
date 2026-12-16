import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

/// A characteristic made up for these tests, standing for a maintenance characteristic.
private let serviceAttribute = UUID(uuidString: "00000000-1111-2222-3333-444444444444")!

@MainActor
@Suite("Maintenance channel")
struct MaintenanceTests {
    private func connected() async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.extraAttributes = [serviceAttribute]
        a.extraValues[serviceAttribute] = Data([0x2A])
        let h = Harness(world: world)
        try await h.select(a)
        return (h, a)
    }

    @Test("Opening needs a ready connection")
    func needsConnection() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        await #expect(throws: XRCError.noSelection) { try await h.remote.beginMaintenanceSession() }
        try await h.select(a)
        h.remote.disconnect()
        await h.settle()
        await #expect(throws: XRCError.notConnected) { try await h.remote.beginMaintenanceSession() }
    }

    @Test("A session reads, writes and receives notifications on the existing connection")
    func readWriteNotify() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        #expect(session.contains(serviceAttribute))
        #expect(try await session.read(serviceAttribute) == Data([0x2A]))
        try await session.write(Data([1, 2]), to: serviceAttribute)
        #expect(h.central.writes.last?.data == Data([1, 2]))
        let stream = try await session.notifications(from: serviceAttribute)
        var iterator = stream.makeAsyncIterator()
        a.send(Data([7]), from: serviceAttribute)
        #expect(await iterator.next() == Data([7]))
        // One connection only: no second Bluetooth engine.
        #expect(h.central.maximumConnections == 1)
        #expect(h.central.connectRequests.count == 1)
        await #expect(throws: XRCError.communicationFailed("characteristic not found")) {
            try await session.read(UUID())
        }
    }

    @Test("Public commands are refused while a session is open, and accepted again after it ends")
    func publicCommandsBusy() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        await #expect(throws: XRCError.busy) { try await h.remote.vibrate() }
        await #expect(throws: XRCError.busy) { try await h.remote.beginMaintenanceSession() }
        // Events keep being delivered.
        let recorder = EventRecorder(h.remote.events())
        await h.settle()
        a.press()
        await h.settle()
        #expect(recorder.events.count == 1)
        session.end()
        #expect(!session.isOpen)
        try await h.remote.vibrate()
    }

    @Test("A disconnection ends the session for good: no reuse after reconnection")
    func endsOnDisconnection() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        let stream = try await session.notifications(from: serviceAttribute)
        let reader = Task { var values: [Data] = []; for await value in stream { values.append(value) }; return values }
        a.leaveRange()
        await h.settle()
        #expect(!session.isOpen)
        #expect(await reader.value.isEmpty)
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        await #expect(throws: XRCError.notConnected) { try await session.read(serviceAttribute) }
        await #expect(throws: XRCError.notConnected) { try await session.write(Data([1]), to: serviceAttribute) }
        // Public commands work again; a new session can be opened.
        try await h.remote.vibrate()
        let next = try await h.remote.beginMaintenanceSession()
        #expect(next.isOpen)
    }

    @Test("forget() and a new selection end the session")
    func endsOnForget() async throws {
        let (h, _) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        h.remote.forget()
        #expect(!session.isOpen)
    }

    @Test("A session released by its owner no longer blocks public commands")
    func releasedSession() async throws {
        let (h, _) = try await connected()
        var session: XRCMaintenanceSession? = try await h.remote.beginMaintenanceSession()
        #expect(session?.isOpen == true)
        session = nil
        try await h.remote.vibrate()
    }

    @Test("Ending turns off the notifications the session turned on, not the engine's")
    func endTurnsOffNotifications() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        _ = try await session.notifications(from: serviceAttribute)
        #expect(h.central.notifying[a.id]?.contains(serviceAttribute) == true)
        session.end()
        await h.settle()
        #expect(h.central.notifying[a.id]?.contains(serviceAttribute) != true)
        #expect(h.central.notifying[a.id]?.isEmpty == false)
    }

    @Test("A session doesn't keep the remote alive")
    func noRetainCycle() async throws {
        var h: Harness? = try await connected().0
        let session = try await h!.remote.beginMaintenanceSession()
        weak let remote = h?.remote
        h = nil
        #expect(remote == nil)
        #expect(!session.isOpen)
        await #expect(throws: XRCError.notConnected) { try await session.read(serviceAttribute) }
    }

    @Test("A new session isn't silenced by the end of the previous one")
    func consecutiveSessions() async throws {
        let (h, a) = try await connected()
        let first = try await h.remote.beginMaintenanceSession()
        _ = try await first.notifications(from: serviceAttribute)
        first.end()
        let second = try await h.remote.beginMaintenanceSession()
        let stream = try await second.notifications(from: serviceAttribute)
        await h.settle()
        #expect(h.central.notifying[a.id]?.contains(serviceAttribute) == true)
        a.send(Data([7]), from: serviceAttribute)
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == Data([7]))
        second.end()
    }

    @Test("A session released without end() turns its notifications off")
    func releasedSessionTurnsOffNotifications() async throws {
        let (h, a) = try await connected()
        var session: XRCMaintenanceSession? = try await h.remote.beginMaintenanceSession()
        _ = try await session!.notifications(from: serviceAttribute)
        session = nil
        await h.settle()
        #expect(h.central.notifying[a.id]?.contains(serviceAttribute) != true)
    }
}
