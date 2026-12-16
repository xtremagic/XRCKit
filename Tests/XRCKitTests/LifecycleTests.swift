import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@MainActor
@Suite("Lifecycle and Bluetooth availability")
struct LifecycleTests {
    @Test("Creating a remote has no side effect")
    func noSideEffectAtCreation() async {
        let world = SimulatedWorld()
        world.add("XRC-0001")
        let h = Harness(world: world, mode: .accessorySetupKit)
        await h.settle()
        #expect(h.central.activateCount == 0)
        #expect(h.picker.activateCount == 0)
        #expect(h.remote.availability == .notStarted)
        #expect(h.remote.connectionState == .noSelection)
    }

    @Test("Starting without a selection doesn't use Bluetooth, connects nothing and doesn't scan")
    func startWithoutSelection() async {
        let world = SimulatedWorld()
        world.add("XRC-0001")
        world.add("XRC-0002")
        let h = Harness(world: world)
        h.remote.start()
        await h.settle()
        #expect(h.central.activateCount == 0)
        #expect(h.remote.availability == .notStarted)
        #expect(h.central.connectRequests.isEmpty)
        #expect(!h.central.isScanning)
        #expect(h.remote.connectionState == .noSelection)
    }

    @Test("Starting twice is harmless")
    func startTwice() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        h.remote.start()
        h.remote.start()
        await h.settle()
        #expect(h.central.activateCount == 1)
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.maximumConnections == 1)
    }

    @Test("Bluetooth off: the remote waits, then connects when Bluetooth comes on")
    func bluetoothOff() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        world.availability = .poweredOff
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        h.remote.start()
        await h.settle()
        #expect(h.remote.availability == .poweredOff)
        #expect(h.remote.connectionState == .waitingForRemote)
        #expect(h.central.connectRequests.isEmpty)
        world.setAvailability(.poweredOn)
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.connectRequests == [a.id])
    }

    @Test("Bluetooth turned off while connected, then on again")
    func bluetoothTurnedOffWhileConnected() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        h.remote.start()
        try await h.select(a)
        a.press()
        await h.settle()
        #expect(h.remote.isButtonPressed == true)
        world.setAvailability(.poweredOff)
        await h.settle()
        #expect(h.remote.connectionState == .waitingForRemote)
        #expect(h.remote.isButtonPressed == nil)
        await #expect(throws: XRCError.bluetoothUnavailable(.poweredOff)) { try await h.remote.vibrate() }
        world.setAvailability(.poweredOn)
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.isButtonPressed == true)
    }

    @Test("Permission denied is reported and commands are refused")
    func permissionDenied() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        world.availability = .unauthorized
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        h.remote.start()
        await h.settle()
        #expect(h.remote.availability == .unauthorized)
        #expect(h.central.connectRequests.isEmpty)
        await #expect(throws: XRCError.bluetoothUnavailable(.unauthorized)) { try await h.remote.vibrate() }
        await #expect(throws: XRCError.bluetoothUnavailable(.unauthorized)) {
            try await h.remote.waitUntilConnected(timeout: .seconds(5))
        }
    }

    @Test("Unsupported device")
    func unsupported() async {
        let world = SimulatedWorld()
        world.availability = .unsupported
        let h = Harness(world: world)
        _ = h.remote.nearbyRemotes()
        await h.settle()
        #expect(h.remote.availability == .unsupported)
    }

    @Test("A pending wait fails when permission is withdrawn")
    func permissionWithdrawnWhileWaiting() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.isInRange = false
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        h.remote.start()
        await h.settle()
        let wait = h.remote.waitTask(timeout: .seconds(5))
        await h.settle()
        world.setAvailability(.unauthorized)
        #expect(await wait.value == .bluetoothUnavailable(.unauthorized))
    }

    @Test("A nearby stream ends when its remote is released")
    func nearbyStreamEndsWithRemote() async {
        var h: Harness? = Harness()
        let stream = h!.remote.nearbyRemotes()
        let reader = Task { for await _ in stream {}; return true }
        await Task.yield()
        h = nil
        let watchdog = Task { try await Task.sleep(for: .seconds(5)); reader.cancel() }
        #expect(await reader.value)
        #expect(!watchdog.isCancelled)
        watchdog.cancel()
    }

    @Test("The remote is released when no longer referenced")
    func noLeak() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        weak var weakRemote: XRCRemote?
        var recorder: EventRecorder?
        do {
            let h = Harness(world: world)
            weakRemote = h.remote
            h.remote.start()
            try await h.select(a)
            recorder = EventRecorder(h.remote.events())
            _ = h.remote.nearbyRemotes()
            a.press()
            await h.settle()
            try await h.remote.vibrate(.short)
            h.remote.disconnect()
            await h.settle()
        }
        await world.settle()
        #expect(weakRemote == nil)
        // Its event streams end.
        await world.settle()
        #expect(recorder?.finished == true)
    }
}
