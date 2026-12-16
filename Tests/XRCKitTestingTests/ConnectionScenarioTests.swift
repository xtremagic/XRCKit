import Foundation
import Testing
import XRCKit
import XRCKitTesting

// Public API only: what a developer can do with XRCKitTesting, checked against the behaviors known from
// the firmware source and the Core Bluetooth contract, not against XRCKit's own encoders.

@MainActor
@Suite("Virtual remotes: connection")
struct ConnectionScenarioTests {
    @Test("A virtual remote connects without Bluetooth, and its firmware is reported")
    func quickStart() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(name: "XRC-Demo")
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        #expect(remote.connectionState == .connected)
        #expect(remote.availability == .poweredOn)
        #expect(remote.selection == XRCRemoteIdentity(id: virtual.id, name: "XRC-Demo"))
        #expect(remote.device?.firmwareVersion == "2.1.2")
        #expect(remote.device?.support == .verified)
        #expect(virtual.isConnected && virtual.connectionCount == 1)
    }

    @Test("An unrecognized firmware stays connected; its commands are refused")
    func incompatibleFirmware() async throws {
        let (_, virtual, remote) = try await connectedRemote(firmware: .unrecognized)
        #expect(remote.connectionState == .connected)
        #expect(remote.device?.support == .unsupported)
        await #expect(throws: XRCError.incompatibleFirmware) { try await remote.vibrate() }
        #expect(virtual.playbacks.isEmpty)
    }

    @Test("The 2.1 profiles: another 2.1.x build reports its version; the first build reports none")
    func legacyProfiles() async throws {
        let (_, _, later) = try await connectedRemote(firmware: .v2_1_x(version: "2.1.1-dev"))
        #expect(later.device?.firmwareVersion == "2.1.1-dev")
        #expect(later.device?.support == .assumedCompatible)
        #expect(later.screen.supportsImages)
        let (_, _, first) = try await connectedRemote(firmware: .v2_1_firstBuild)
        #expect(first.device?.firmwareVersion == nil)
        #expect(first.device?.support == .assumedCompatible)
        #expect(!first.screen.supportsImages)
        #expect(first.screen.supportsText)
    }

    @Test("Nearby remotes are listed, strongest first, and leave the list when out of reach")
    func nearby() async throws {
        let simulator = XRCSimulator()
        let near = simulator.addRemote(name: "Near")
        near.signalStrength = -40
        let far = simulator.addRemote(name: "Far")
        far.signalStrength = -80
        let remote = simulator.makeRemote(configuration: coreBluetooth())
        let lists = Recorder(remote.nearbyRemotes())
        await simulator.settle()
        #expect(lists.values.last?.map(\.name) == ["Near", "Far"])
        far.leaveRange()
        await simulator.advance(by: .seconds(6))
        #expect(lists.values.last?.map(\.name) == ["Near"])
        far.returnToRange()
        await simulator.settle()
        #expect(lists.values.last?.map(\.name) == ["Near", "Far"])
        lists.cancel()
    }

    @Test("AccessorySetupKit mode: the simulated picker chooses, or the user cancels")
    func picker() async throws {
        let simulator = XRCSimulator()
        simulator.addRemote(name: "A").leaveRange()
        let b = simulator.addRemote(name: "B")
        var configuration = XRCConfiguration()
        configuration.selectionMode = .accessorySetupKit
        let remote = simulator.makeRemote(configuration: configuration)
        let identity = try await remote.select()
        #expect(identity.id == b.id)
        await simulator.settle()
        #expect(remote.connectionState == .connected)
        simulator.pickerResponse = .cancel
        await #expect(throws: XRCError.selectionCancelled) { try await remote.select() }
        #expect(remote.selection?.id == b.id)
        simulator.pickerResponse = .remote(UUID())
        await #expect(throws: XRCError.selectionFailed) { try await remote.select() }
        #expect(remote.selection?.id == b.id)
    }

    @Test("The state at start can't be changed on a connected remote")
    func stateAtStart() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.holdButtonAtStart()
        virtual.magnetAtStart()
        await simulator.settle()
        #expect(!virtual.isButtonPressed)
        #expect(!virtual.isMagnetPresent)
        #expect(remote.isButtonPressed == nil)
    }

    @Test("Out of reach: the connection is lost, XRCKit waits, then reconnects on its own")
    func outOfReach() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.leaveRange()
        await simulator.advance(by: .seconds(5))
        #expect(remote.connectionState == .waitingForRemote)
        #expect(remote.lastDisconnection?.reason == .connectionLost)
        virtual.returnToRange()
        await simulator.settle()
        #expect(remote.connectionState == .connected)
    }

    @Test("A restart of the remote: disconnection, new boot, reconnection, input states unknown again")
    func restart() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.pressButton()
        await simulator.settle()
        #expect(remote.isButtonPressed == true)
        virtual.restart()
        await simulator.settle()
        #expect(remote.connectionState == .connected)
        #expect(remote.lastDisconnection?.reason == .connectionLost)
        // Firmware 2.1.x has no input state to read: the button still held isn't known after a boot.
        #expect(remote.isButtonPressed == nil)
    }

    @Test("Turned off: XRCKit waits for the remote; turned on: it reconnects")
    func power() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.powerOff()
        await simulator.advance(by: .seconds(6))
        #expect(remote.connectionState == .waitingForRemote)
        #expect(!virtual.isConnected)
        virtual.powerOn()
        await simulator.settle()
        #expect(remote.connectionState == .connected)
    }

    @Test("Voluntary disconnection and forget")
    func disconnectAndForget() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        remote.disconnect()
        await simulator.settle()
        #expect(remote.connectionState == .idle)
        #expect(remote.lastDisconnection?.reason == .requested)
        #expect(!virtual.isConnected)
        remote.start()
        await simulator.settle()
        #expect(remote.connectionState == .connected)
        remote.forget()
        await simulator.settle()
        #expect(remote.connectionState == .noSelection)
        #expect(!virtual.isConnected)
    }

    @Test("Bluetooth turned off and on again")
    func bluetoothOff() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        simulator.availability = .poweredOff
        await simulator.settle()
        #expect(remote.availability == .poweredOff)
        #expect(remote.connectionState == .waitingForRemote)
        #expect(!virtual.isConnected)
        simulator.availability = .poweredOn
        await simulator.settle()
        #expect(remote.connectionState == .connected)
    }

    @Test("Bluetooth not authorized: nothing connects")
    func unauthorized() async throws {
        let simulator = XRCSimulator()
        simulator.availability = .unauthorized
        let virtual = simulator.addRemote()
        await #expect(throws: XRCError.notConnected) { try await simulator.makeRemote(connectedTo: virtual) }
        #expect(!virtual.isConnected)
    }

    @Test("A remote that refuses connections stays unreachable")
    func refusedConnection() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote()
        virtual.faults.refusesConnections = true
        let remote = simulator.makeRemote(configuration: coreBluetooth())
        await #expect(throws: XRCError.notConnected) { try await simulator.connect(remote, to: virtual) }
        virtual.faults.refusesConnections = false
        await simulator.advance(by: .seconds(30))
        #expect(remote.connectionState == .connected)
    }

    @Test("waitUntilConnected times out in virtual time, without waiting")
    func waitTimeout() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote()
        virtual.leaveRange()
        let remote = simulator.makeRemote(configuration: coreBluetooth())
        try await remote.select(virtual.nearbyRemote)
        let start = simulator.now
        await #expect(throws: XRCError.timedOut) {
            try await simulator.run { try await remote.waitUntilConnected(timeout: .seconds(30)) }
        }
        #expect(simulator.now - start == .seconds(30))
    }

    @Test("Several remotes, each with its own app connection and its own state")
    func severalRemotes() async throws {
        let simulator = XRCSimulator()
        let a = simulator.addRemote(name: "A")
        let b = simulator.addRemote(name: "B", firmware: .experimental2_2())
        var first = XRCConfiguration()
        first.selectionKey = "first"
        var second = XRCConfiguration()
        second.selectionKey = "second"
        let remoteA = try await simulator.makeRemote(connectedTo: a, configuration: first)
        let remoteB = try await simulator.makeRemote(connectedTo: b, configuration: second)
        let eventsA = Recorder(remoteA.events())
        let eventsB = Recorder(remoteB.events())
        await simulator.settle()
        a.click()
        b.setMagnet(true)
        await simulator.settle()
        #expect(eventsA.kinds == [.buttonPressed, .buttonReleased])
        #expect(eventsB.kinds == [.magnetDetected])
        #expect(remoteB.device?.firmwareVersion == "2.2.0")
        #expect(b.firmware.isExperimental && !a.firmware.isExperimental)
    }

    @Test("Two simulators never see each other's remotes, even with the same identifier")
    func isolation() async throws {
        let id = UUID()
        let one = XRCSimulator()
        let two = XRCSimulator()
        let a = one.addRemote(id: id)
        let b = two.addRemote(id: id)
        let remoteOne = try await one.makeRemote(connectedTo: a)
        let remoteTwo = try await two.makeRemote(connectedTo: b)
        let eventsTwo = Recorder(remoteTwo.events())
        await two.settle()
        a.click()
        await one.settle()
        await two.settle()
        #expect(eventsTwo.values.isEmpty)
        #expect(remoteOne.isButtonPressed == false && remoteTwo.isButtonPressed == nil)
    }

    @Test("A relaunched app remembers its selection; the remote kept its state")
    func relaunch() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote()
        var first: XRCRemote? = try await simulator.makeRemote(connectedTo: virtual)
        try await first?.showText(XRCScreenText("7♥"))
        first?.disconnect()
        first = nil
        let relaunched = simulator.makeRemote(configuration: coreBluetooth())
        #expect(relaunched.selection?.id == virtual.id)
        relaunched.start()
        await simulator.settle()
        #expect(relaunched.connectionState == .connected)
        // Firmware 2.1.1 and later clear the screen when the app disconnects.
        #expect(virtual.screen.content == .blank)
        #expect(virtual.screen.history.contains(.text("7{H}")))
    }

    @Test("Nothing is kept alive after use")
    func noLeak() async throws {
        weak var weakSimulator: XRCSimulator?
        weak var weakVirtual: XRCVirtualRemote?
        weak var weakRemote: XRCRemote?
        do {
            let (simulator, virtual, remote) = try await connectedRemote()
            let events = Recorder(remote.events())
            virtual.click()
            await simulator.settle()
            events.cancel()
            weakSimulator = simulator
            weakVirtual = virtual
            weakRemote = remote
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(weakRemote == nil)
        #expect(weakSimulator == nil)
        #expect(weakVirtual == nil)
    }

    private func coreBluetooth() -> XRCConfiguration {
        var configuration = XRCConfiguration()
        configuration.selectionMode = .coreBluetooth
        return configuration
    }
}
