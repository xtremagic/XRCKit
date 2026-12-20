#if os(iOS)
import Foundation
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The dashboard's side of the automatic connection, on a virtual remote: what it shows and logs, and that it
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

    private func relaunch(_ simulator: XRCSimulator, autoConnect: Bool = true) -> XRCDashboardModel {
        var configuration = XRCConfiguration()
        configuration.selectionMode = .coreBluetooth
        configuration.connectsAutomatically = autoConnect
        return XRCDashboardModel(remote: simulator.makeRemote(configuration: configuration), isVirtual: true,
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

    @Test func theVirtualRemoteStaysConnectedInTheBackground() async throws {
        let (simulator, _) = try await remembered()
        let model = relaunch(simulator)
        await simulator.settle()
        model.sceneChanged(to: .background)
        #expect(model.remote.connectionState == .connected)
        #expect(model.idleReason == nil)
        model.sceneChanged(to: .active)
    }

    @Test func settingsAreRememberedAndOnByDefault() {
        let defaults = defaults()
        let settings = XRCDashboardSettings(defaults: defaults, keyPrefix: "Test")
        #expect(settings.connectsAutomatically)
        #expect(settings.releasesRemoteInBackground)
        settings.connectsAutomatically = false
        settings.releasesRemoteInBackground = false
        #expect(defaults.object(forKey: "Test.connectsAutomatically") as? Bool == false)
        let next = XRCDashboardSettings(defaults: defaults, keyPrefix: "Test")
        #expect(!next.connectsAutomatically)
        #expect(!next.releasesRemoteInBackground)
        // The model reads the value the remote was created with, as the app creates it from the settings.
        var configuration = XRCConfiguration()
        configuration.connectsAutomatically = next.connectsAutomatically
        let model = XRCDashboardModel(remote: XRCSimulator().makeRemote(configuration: configuration), settings: next)
        #expect(!model.connectsAutomatically)
        #expect(XRCDashboardModel(remote: XRCSimulator().makeRemote(), settings: next).connectsAutomatically)
    }
}
#endif
