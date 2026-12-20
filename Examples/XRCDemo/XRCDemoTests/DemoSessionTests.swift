import Foundation
import Testing
import XRCKit
import XRCKitUI
@testable import XRCDemo

@MainActor
struct DemoSessionTests {
    private func defaults() -> UserDefaults {
        let name = "XRCDemoTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func startsWithThePhysicalRemoteAndRemembersTheChosenMode() {
        let defaults = defaults()
        let session = DemoSession(defaults: defaults)
        #expect(session.mode == .physical)
        #expect(session.simulator == nil && session.virtualRemote == nil)

        session.switchMode(to: .virtual)
        #expect(session.mode == .virtual)
        #expect(session.virtualRemote != nil)
        #expect(DemoSession(defaults: defaults).mode == .virtual)

        session.switchMode(to: .physical)
        #expect(session.simulator == nil && session.virtualRemote == nil)
        #expect(DemoSession(defaults: defaults).mode == .physical)
    }

    @Test func theVirtualRemoteIsChosenAndConnectedWithoutBluetooth() async throws {
        let session = DemoSession(mode: .virtual, defaults: defaults())
        let remote = session.model.remote
        _ = try await remote.select()
        try await remote.waitUntilConnected(timeout: .seconds(5))
        #expect(remote.selection?.name == "XRC Virtual")
        #expect(remote.device?.firmwareVersion == "2.1.2")
        #expect(remote.availability == .poweredOn)
    }

    @Test func switchingModeClosesTheVirtualConnection() async throws {
        let session = DemoSession(mode: .virtual, defaults: defaults())
        let virtualRemote = session.model.remote
        _ = try await virtualRemote.select()
        try await virtualRemote.waitUntilConnected(timeout: .seconds(5))
        let virtual = try #require(session.virtualRemote)
        session.virtualPitch = 45
        let generation = session.generation
        session.switchMode(to: .physical)
        #expect(virtualRemote.connectionState == .idle)
        #expect(!virtual.isPlayingMotion)
        #expect(session.virtualPitch == 0)
        #expect(session.generation == generation + 1)
        // The physical remote isn't used until the user connects it.
        #expect(session.model.remote.availability == .notStarted)
    }

    @Test func switchingModePausesTheVirtualRemote() async throws {
        let session = DemoSession(mode: .virtual, defaults: defaults())
        let remote = session.model.remote
        _ = try await remote.select()
        try await remote.waitUntilConnected(timeout: .seconds(5))
        let simulator = try #require(session.simulator)
        session.switchMode(to: .physical)
        #expect(remote.connectionState == .idle)
        // A pause, not a disconnection: nothing is remembered.
        #expect(remote.lastDisconnection?.reason == .requested)
        let relaunched = simulator.makeRemote(configuration: {
            var configuration = XRCConfiguration()
            configuration.selectionKey = "virtual"
            return configuration
        }())
        #expect(relaunched.connectionState == .connecting)
    }

    /// The settings keep XRCDemo's keys, so that the values chosen before XRCKitUI are kept.
    @Test func settingsAreRememberedUnderXRCDemosKeys() {
        let defaults = defaults()
        defaults.set(false, forKey: "XRCDemo.connectsAutomatically")
        let session = DemoSession(mode: .virtual, defaults: defaults)
        #expect(!session.settings.connectsAutomatically)
        #expect(session.settings.releasesRemoteInBackground)
        session.settings.releasesRemoteInBackground = false
        #expect(defaults.object(forKey: "XRCDemo.releasesRemoteInBackground") as? Bool == false)
        #expect(!DemoSession(mode: .virtual, defaults: defaults).settings.releasesRemoteInBackground)
    }
}
