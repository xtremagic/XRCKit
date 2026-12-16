import Foundation
import Testing
import XRCKit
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
        let session = DemoSession(defaults: defaults, log: EventLog(capacity: 20))
        #expect(session.mode == .physical)
        #expect(session.model.mode == .physical)
        #expect(session.simulator == nil && session.virtualRemote == nil)

        session.switchMode(to: .virtual)
        #expect(session.model.mode == .virtual)
        #expect(session.virtualRemote != nil)
        #expect(DemoSession(defaults: defaults, log: EventLog(capacity: 20)).mode == .virtual)

        session.switchMode(to: .physical)
        #expect(session.simulator == nil && session.virtualRemote == nil)
        #expect(DemoSession(defaults: defaults, log: EventLog(capacity: 20)).mode == .physical)
    }

    @Test func theVirtualRemoteIsChosenAndConnectedWithoutBluetooth() async throws {
        let session = DemoSession(mode: .virtual, defaults: defaults(), log: EventLog(capacity: 20))
        let model = session.model
        await model.chooseRemote()
        try await model.remote.waitUntilConnected(timeout: .seconds(5))
        #expect(model.remote.selection?.name == "XRC Virtual")
        #expect(model.remote.device?.firmwareVersion == "2.1.2")
        #expect(model.remote.availability == .poweredOn)
    }

    @Test func switchingModeClosesTheVirtualConnection() async throws {
        let session = DemoSession(mode: .virtual, defaults: defaults(), log: EventLog(capacity: 20))
        let virtualModel = session.model
        await virtualModel.chooseRemote()
        try await virtualModel.remote.waitUntilConnected(timeout: .seconds(5))
        let virtual = try #require(session.virtualRemote)
        session.virtualPitch = 45
        let generation = session.generation
        session.switchMode(to: .physical)
        #expect(virtualModel.remote.connectionState == .idle)
        #expect(!virtual.isPlayingMotion)
        #expect(session.virtualPitch == 0)
        #expect(session.generation == generation + 1)
        // The physical remote isn't used until the user connects it.
        #expect(session.model.remote.availability == .notStarted)
    }
}
