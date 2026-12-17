import Foundation
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCDemo

/// XRCDemo's side of the automatic connection, on a virtual remote: what it shows and logs, and that it
/// pauses rather than disconnects when it lets go of the remote on its own.
@MainActor
struct AutomaticConnectionTests {
    private func defaults() -> UserDefaults {
        let name = "XRCDemoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    /// A simulator whose remote was chosen in an earlier "launch".
    private func remembered() async throws -> (XRCSimulator, XRCVirtualRemote) {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let earlier = try await simulator.makeRemote(connectedTo: virtual)
        // The earlier launch ends: its connection goes, without a disconnection request.
        earlier.pause()
        await simulator.settle()
        #expect(!virtual.isConnected)
        return (simulator, virtual)
    }

    private func relaunch(_ simulator: XRCSimulator, autoConnect: Bool = true) -> DemoModel {
        var configuration = XRCConfiguration()
        configuration.selectionMode = .coreBluetooth
        configuration.connectsAutomatically = autoConnect
        return DemoModel(remote: simulator.makeRemote(configuration: configuration), mode: .virtual,
                         connectsAutomatically: autoConnect, log: EventLog(capacity: 50))
    }

    @Test func theRememberedRemoteConnectsAtLaunch() async throws {
        let (simulator, virtual) = try await remembered()
        let model = relaunch(simulator)
        #expect(RemoteStatus(model.remote) == .connecting)
        #expect(model.log.entries.first?.details.contains("Connecting automatically") == true)
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .connected)
        #expect(virtual.isConnected)
        #expect(model.idleReason == nil)
    }

    @Test func aDisconnectionIsShownAndRememberedAtTheNextLaunch() async throws {
        let (simulator, _) = try await remembered()
        let model = relaunch(simulator)
        await simulator.settle()
        model.disconnect()
        #expect(model.idleReason == .disconnectedByUser)
        #expect(RemoteStatus(model.remote) == .disconnected)

        let next = relaunch(simulator)
        await simulator.settle()
        #expect(RemoteStatus(next.remote) == .disconnected)
        #expect(next.idleReason == .disconnectedByUser)
        next.connect()
        await simulator.settle()
        #expect(RemoteStatus(next.remote) == .connected)
        #expect(next.idleReason == nil)
    }

    @Test func autoConnectOffWaitsForConnect() async throws {
        let (simulator, _) = try await remembered()
        let model = relaunch(simulator, autoConnect: false)
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .disconnected)
        #expect(model.idleReason == .autoConnectOff)
    }

    @Test func theBackgroundPausesWithoutDisconnecting() async throws {
        let (simulator, virtual) = try await remembered()
        let model = relaunch(simulator)
        await simulator.settle()
        model.enteredBackground(releasesRemote: true)
        await simulator.settle()
        #expect(!virtual.isConnected)
        #expect(model.idleReason == .pausedInBackground)
        model.becameActive()
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .connected)

        // A relaunch after the app was released in the background connects as usual.
        model.enteredBackground(releasesRemote: true)
        let next = relaunch(simulator)
        await simulator.settle()
        #expect(RemoteStatus(next.remote) == .connected)
    }

    @Test func theBackgroundDoesNothingWhenTurnedOffOrDisconnected() async throws {
        let (simulator, virtual) = try await remembered()
        let model = relaunch(simulator)
        await simulator.settle()
        model.enteredBackground(releasesRemote: false)
        await simulator.settle()
        #expect(virtual.isConnected)
        model.becameActive()

        model.disconnect()
        model.enteredBackground(releasesRemote: true)
        model.becameActive()
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .disconnected)
        #expect(model.idleReason == .disconnectedByUser)
    }

    @Test func waitingAndBluetoothOffAreShown() async throws {
        let (simulator, virtual) = try await remembered()
        let model = relaunch(simulator)
        await simulator.settle()
        virtual.isInRange = false
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .waitingForRemote)
        simulator.availability = .poweredOff
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .bluetoothOff)
        simulator.availability = .unauthorized
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .bluetoothNotAllowed)
        simulator.availability = .poweredOn
        virtual.isInRange = true
        await simulator.settle()
        #expect(RemoteStatus(model.remote) == .connected)
        model.forget()
        #expect(RemoteStatus(model.remote) == .noRemoteSelected)
    }

    @Test func switchingModePausesTheVirtualRemote() async throws {
        let session = DemoSession(mode: .virtual, defaults: defaults(), log: EventLog(capacity: 20))
        let model = session.model
        await model.chooseRemote()
        try await model.remote.waitUntilConnected(timeout: .seconds(5))
        let simulator = try #require(session.simulator)
        session.switchMode(to: .physical)
        #expect(model.remote.connectionState == .idle)
        // A pause, not a disconnection: nothing is remembered.
        #expect(model.remote.lastDisconnection?.reason == .requested)
        let relaunched = simulator.makeRemote(configuration: {
            var configuration = XRCConfiguration()
            configuration.selectionKey = "virtual"
            return configuration
        }())
        #expect(relaunched.connectionState == .connecting)
    }

    @Test func theVirtualRemoteStaysConnectedInTheBackground() async throws {
        let session = DemoSession(mode: .virtual, defaults: defaults(), log: EventLog(capacity: 20))
        await session.model.chooseRemote()
        try await session.model.remote.waitUntilConnected(timeout: .seconds(5))
        session.sceneChanged(to: .background)
        #expect(session.model.remote.connectionState == .connected)
        #expect(session.model.idleReason == nil)
        session.sceneChanged(to: .active)
    }

    @Test func settingsAreRememberedAndOnByDefault() {
        let defaults = defaults()
        let session = DemoSession(mode: .virtual, defaults: defaults, log: EventLog(capacity: 20))
        #expect(session.connectsAutomatically)
        #expect(session.releasesRemoteInBackground)
        session.connectsAutomatically = false
        session.releasesRemoteInBackground = false
        let next = DemoSession(mode: .virtual, defaults: defaults, log: EventLog(capacity: 20))
        #expect(!next.connectsAutomatically)
        #expect(!next.releasesRemoteInBackground)
        #expect(!next.model.connectsAutomatically)
    }
}
