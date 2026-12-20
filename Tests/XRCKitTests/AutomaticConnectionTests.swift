import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@MainActor
@Suite("Automatic connection, disconnection on request and pause")
struct AutomaticConnectionTests {
    // MARK: At creation

    @Test("A remembered remote is connected as soon as the XRCRemote is created")
    func connectsAtCreation() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)), connectsAutomatically: true)
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.activateCount == 1)
        #expect(h.central.connectRequests == [a.id])
        #expect(!h.central.isScanning)
    }

    @Test("The connection starts on the next turn: an instance discarded at once never uses Bluetooth")
    func discardedInstanceUsesNoBluetooth() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let central = world.makeCentral()
        weak var discarded: XRCRemote?
        do {
            // As a SwiftUI view's `@State` initial value evaluated again, then dropped.
            let remote = XRCRemote(configuration: XRCConfiguration(), resolvedMode: .coreBluetooth,
                                   backend: XRCBackend(central: central, picker: nil,
                                                       store: MemoryStore(XRCRemoteIdentity(a)), clock: world.clock))
            #expect(remote.connectionState == .connecting)
            discarded = remote
        }
        await world.settle(40)
        #expect(discarded == nil)
        #expect(central.activateCount == 0)
        #expect(central.connectRequests.isEmpty)
        #expect(!a.isConnected)
    }

    @Test("Calls made right after creation win over the planned connection")
    func callsRightAfterCreation() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let disconnected = Harness(world: world, store: store, connectsAutomatically: true)
        disconnected.remote.disconnect()
        await disconnected.settle()
        #expect(disconnected.remote.connectionState == .idle)
        #expect(disconnected.central.activateCount == 0)
        #expect(store.isDisconnectedOnRequest)

        let other = MemoryStore(XRCRemoteIdentity(a))
        let paused = Harness(world: world, store: other, connectsAutomatically: true)
        paused.remote.pause()
        await paused.settle()
        #expect(paused.remote.connectionState == .idle)
        #expect(paused.central.activateCount == 0)
        paused.remote.resume()
        await paused.settle()
        #expect(paused.remote.connectionState == .connected)
        #expect(!other.isDisconnectedOnRequest)
        paused.remote.disconnect()

        let waiting = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)), connectsAutomatically: true)
        try await waiting.run { try await waiting.remote.waitUntilConnected(timeout: .seconds(5)) }
        #expect(waiting.remote.connectionState == .connected)
        #expect(waiting.central.activateCount == 1)
    }

    @Test("Without a remembered remote, creating it uses no Bluetooth and shows no picker")
    func nothingWithoutSelection() async {
        let world = SimulatedWorld()
        _ = world.add("XRC-0001")
        let h = Harness(world: world, mode: .accessorySetupKit, connectsAutomatically: true)
        await h.settle()
        #expect(h.remote.connectionState == .noSelection)
        #expect(h.remote.availability == .notStarted)
        #expect(h.central.activateCount == 0)
        #expect(h.picker.activateCount == 0)
        #expect(h.central.connectRequests.isEmpty)
    }

    @Test("AccessorySetupKit: the remembered remote is connected without showing the picker")
    func accessorySetupKitWithoutPicker() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let picker = SimulatedPicker()
        picker.known = [XRCRemoteIdentity(a)]
        picker.chooser = { Issue.record("the picker must not be shown"); return .failure(.selectionCancelled) }
        let central = world.makeCentral()
        let remote = XRCRemote(configuration: XRCConfiguration(), resolvedMode: .accessorySetupKit,
                               backend: XRCBackend(central: central, picker: picker,
                                                   store: MemoryStore(XRCRemoteIdentity(a)), clock: world.clock))
        await world.settle(40)
        #expect(remote.connectionState == .connected)
        #expect(picker.activateCount == 1)
    }

    @Test("With connectsAutomatically off, nothing happens until start()")
    func optionOff() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)), connectsAutomatically: false)
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(h.central.activateCount == 0)
        h.remote.start()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    @Test("Never another remote: the remembered one is away, a stranger is in reach")
    func neverAnotherRemote() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let stranger = world.add("XRC-0002")
        a.isInRange = false
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)), connectsAutomatically: true)
        await h.advance(.seconds(30))
        #expect(h.remote.connectionState == .waitingForRemote)
        #expect(!h.central.connectRequests.contains(stranger.id))
        #expect(!stranger.isConnected)
        #expect(!h.central.isScanning)
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    // MARK: Disconnection on request

    @Test("disconnect() is remembered: the next launch doesn't connect; start() connects and clears it")
    func disconnectIsRemembered() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        var first: Harness? = Harness(world: world, store: store, connectsAutomatically: true)
        await first?.settle()
        first?.remote.disconnect()
        await first?.settle()
        #expect(store.isDisconnectedOnRequest)
        #expect(!a.isConnected)
        first = nil

        let relaunched = Harness(world: world, store: store, connectsAutomatically: true)
        await relaunched.settle()
        #expect(relaunched.remote.connectionState == .idle)
        #expect(relaunched.central.activateCount == 0)
        relaunched.remote.start()
        await relaunched.settle()
        #expect(relaunched.remote.connectionState == .connected)
        #expect(!store.isDisconnectedOnRequest)
    }

    @Test("A lost connection is never taken as a request: XRCKit reconnects, the next launch too")
    func lossIsNotARequest() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let h = Harness(world: world, store: store, connectsAutomatically: true)
        await h.settle()
        a.powerOff()
        await h.settle()
        #expect(h.remote.connectionState == .waitingForRemote)
        #expect(h.remote.lastDisconnection?.reason == .connectionLost)
        #expect(!store.isDisconnectedOnRequest)
        a.powerOn()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    @Test("The app's termination is never taken as a request")
    func terminationIsNotARequest() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        var first: Harness? = Harness(world: world, store: store, connectsAutomatically: true)
        await first?.settle()
        #expect(first?.remote.connectionState == .connected)
        first = nil
        #expect(!store.isDisconnectedOnRequest)
        let relaunched = Harness(world: world, store: store, connectsAutomatically: true)
        await relaunched.settle()
        #expect(relaunched.remote.connectionState == .connected)
    }

    @Test("A new selection is a request to connect; forget() clears everything")
    func selectionAndForget() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let b = world.add("XRC-0002")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let h = Harness(world: world, store: store, connectsAutomatically: true)
        await h.settle()
        h.remote.disconnect()
        #expect(store.isDisconnectedOnRequest)
        try await h.select(b)
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.selection?.id == b.id)
        #expect(!store.isDisconnectedOnRequest)
        h.remote.disconnect()
        h.remote.forget()
        #expect(store.selection == nil)
        #expect(!store.isDisconnectedOnRequest)
        #expect(h.remote.connectionState == .noSelection)
    }

    @Test("A cancelled picker keeps the selection and the disconnection")
    func cancelledPickerKeepsState() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a), disconnectedOnRequest: true)
        let h = Harness(world: world, mode: .accessorySetupKit, store: store, connectsAutomatically: true)
        h.picker.known = [XRCRemoteIdentity(a)]
        h.picker.nextResult = .failure(.selectionCancelled)
        await #expect(throws: XRCError.selectionCancelled) { try await h.remote.select() }
        await h.settle()
        #expect(store.isDisconnectedOnRequest)
        #expect(h.remote.connectionState == .idle)
        #expect(!a.isConnected)
    }

    // MARK: Pause

    @Test("pause() lets go without remembering it; resume() connects again")
    func pauseAndResume() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let h = Harness(world: world, store: store, connectsAutomatically: true)
        await h.settle()
        h.remote.pause()
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(!a.isConnected)
        #expect(!store.isDisconnectedOnRequest)
        h.remote.resume()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.maximumConnections == 1)
    }

    @Test("resume() never overrides disconnect(), and does nothing without a pause")
    func resumeRespectsDisconnect() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let h = Harness(world: world, store: store, connectsAutomatically: true)
        await h.settle()
        h.remote.resume()
        #expect(h.remote.connectionState == .connected)
        h.remote.disconnect()
        h.remote.pause()
        h.remote.resume()
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(store.isDisconnectedOnRequest)
        // Paused, then disconnected by the user: resume() stays without effect.
        h.remote.start()
        await h.settle()
        h.remote.pause()
        h.remote.disconnect()
        h.remote.resume()
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(!a.isConnected)
    }

    @Test("A paused app on a released remote: the next launch connects as usual")
    func pauseNotRemembered() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        var first: Harness? = Harness(world: world, store: store, connectsAutomatically: true)
        await first?.settle()
        first?.remote.pause()
        first = nil
        let relaunched = Harness(world: world, store: store, connectsAutomatically: true)
        await relaunched.settle()
        #expect(relaunched.remote.connectionState == .connected)
    }

    // MARK: Races and cancellation

    @Test("start() called again and again: one activation, one connection")
    func repeatedStart() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)), connectsAutomatically: true)
        for _ in 0..<5 { h.remote.start() }
        await h.settle()
        h.remote.start()
        await h.settle()
        #expect(h.central.activateCount == 1)
        #expect(h.central.connectRequests == [a.id])
        #expect(h.central.maximumConnections == 1)
        #expect(a.connectionCount == 1)
    }

    @Test("Quick changes between connecting and disconnecting end in the last state asked")
    func quickTransitions() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let h = Harness(world: world, store: store, connectsAutomatically: true)
        h.remote.disconnect()
        h.remote.start()
        h.remote.pause()
        h.remote.resume()
        h.remote.disconnect()
        h.remote.start()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        #expect(h.central.maximumConnections == 1)
        #expect(a.connectionCount == 1)
        #expect(!store.isDisconnectedOnRequest)

        h.remote.start()
        h.remote.disconnect()
        await h.settle()
        #expect(h.remote.connectionState == .idle)
        #expect(!a.isConnected)
        #expect(store.isDisconnectedOnRequest)
    }

    @Test("disconnect() and pause() cancel a pending reconnection: the remote back in reach stays free")
    func pendingReconnectionCancelled() async {
        for usesPause in [false, true] {
            let world = SimulatedWorld()
            let a = world.add("XRC-0001")
            let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)), connectsAutomatically: true)
            await h.settle()
            a.isInRange = false
            await h.advance(.seconds(15))
            #expect(h.remote.connectionState == .waitingForRemote)
            if usesPause { h.remote.pause() } else { h.remote.disconnect() }
            a.returnToRange()
            await h.advance(.seconds(15))
            #expect(h.remote.connectionState == .idle)
            #expect(!a.isConnected)
            #expect(h.central.pendingConnections.isEmpty)
        }
    }

    // MARK: Bluetooth state

    @Test("Bluetooth off at launch, then on: the remembered remote connects")
    func bluetoothOffAtLaunch() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        world.availability = .poweredOff
        let h = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)), connectsAutomatically: true)
        await h.settle()
        #expect(h.remote.connectionState == .waitingForRemote)
        world.setAvailability(.poweredOn)
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    @Test("Authorization revoked: the connection ends without being remembered as a request; restored: it resumes")
    func authorizationRevoked() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let h = Harness(world: world, store: store, connectsAutomatically: true)
        await h.settle()
        world.setAvailability(.unauthorized)
        await h.settle()
        #expect(h.remote.availability == .unauthorized)
        #expect(h.remote.connectionState != .connected)
        #expect(h.remote.lastDisconnection?.reason == .bluetoothUnavailable)
        #expect(!store.isDisconnectedOnRequest)
        await #expect(throws: XRCError.bluetoothUnavailable(.unauthorized)) {
            try await h.remote.waitUntilConnected(timeout: .seconds(1))
        }
        world.setAvailability(.poweredOn)
        await h.settle()
        #expect(h.remote.connectionState == .connected)
    }

    @Test("AccessorySetupKit: a remembered remote removed in Settings is forgotten, not connected")
    func removedInSettingsAtLaunch() async {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let store = MemoryStore(XRCRemoteIdentity(a))
        let picker = SimulatedPicker()
        picker.known = []
        var configuration = XRCConfiguration()
        configuration.connectsAutomatically = true
        let central = world.makeCentral()
        let remote = XRCRemote(configuration: configuration, resolvedMode: .accessorySetupKit,
                               backend: XRCBackend(central: central, picker: picker, store: store, clock: world.clock))
        await world.settle(40)
        #expect(remote.selection == nil)
        #expect(store.selection == nil)
        #expect(remote.connectionState == .noSelection)
        #expect(!a.isConnected)
    }
}

@MainActor
@Suite("Selection storage")
struct SelectionStorageTests {
    private func makeDefaults() -> UserDefaults {
        let name = "XRCKitTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("A record written by XRCKit 0.1 or 0.2 is read: remote remembered, not disconnected")
    func readsEarlierRecords() throws {
        let defaults = makeDefaults()
        let id = UUID()
        defaults.set(Data(#"{"id":"\#(id.uuidString)","name":"XRC"}"#.utf8), forKey: "XRCKit.selection.v1")
        let store = UserDefaultsSelectionStore(defaults: defaults)
        #expect(store.selection == XRCRemoteIdentity(id: id, name: "XRC"))
        #expect(!store.isDisconnectedOnRequest)
    }

    @Test("A record written by 0.3 is still read by the 0.2 format, which ignores the new field")
    func earlierVersionsReadNewRecords() throws {
        struct Version02Record: Decodable { var id: UUID; var name: String }
        let defaults = makeDefaults()
        let store = UserDefaultsSelectionStore(defaults: defaults, selectionKey: "left")
        let identity = XRCRemoteIdentity(id: UUID(), name: "XRC")
        store.selection = identity
        store.isDisconnectedOnRequest = true
        let data = try #require(defaults.data(forKey: "XRCKit.selection.v1.left"))
        let old = try JSONDecoder().decode(Version02Record.self, from: data)
        #expect(old.id == identity.id && old.name == identity.name)
        #expect(UserDefaultsSelectionStore(defaults: defaults, selectionKey: "left").isDisconnectedOnRequest)
        #expect(!UserDefaultsSelectionStore(defaults: defaults).isDisconnectedOnRequest)
    }

    @Test("The mark follows its remote: kept for the same one, cleared for another, removed with the selection")
    func markFollowsSelection() {
        let defaults = makeDefaults()
        let store = UserDefaultsSelectionStore(defaults: defaults)
        store.isDisconnectedOnRequest = true
        #expect(!store.isDisconnectedOnRequest)   // no selection: nothing to mark
        let a = XRCRemoteIdentity(id: UUID(), name: "XRC")
        store.selection = a
        store.isDisconnectedOnRequest = true
        store.selection = XRCRemoteIdentity(id: a.id, name: "Renamed")
        #expect(store.isDisconnectedOnRequest)
        store.selection = XRCRemoteIdentity(id: UUID(), name: "XRC")
        #expect(!store.isDisconnectedOnRequest)
        store.isDisconnectedOnRequest = true
        store.selection = nil
        #expect(defaults.data(forKey: "XRCKit.selection.v1") == nil)
        store.selection = a
        #expect(!store.isDisconnectedOnRequest)
    }
}
