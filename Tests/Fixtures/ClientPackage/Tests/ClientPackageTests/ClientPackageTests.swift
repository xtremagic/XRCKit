import Foundation
import Testing
import MaintenanceClient
import PublicClient
import XRCKit

@MainActor
@Suite("Client package")
struct ClientPackageTests {
    @Test("A maintenance tool from another package uses the maintenance channel")
    func maintenanceAcrossPackages() async {
        let remote = PublicUsage.makeRemote()
        let tool = MaintenanceTool(remote: remote)
        await #expect(throws: XRCError.noSelection) { try await tool.readRaw(UUID()) }
        // Nothing touched Bluetooth.
        #expect(remote.availability == .notStarted)
        #expect(remote.connectionState == .noSelection)
    }

    @Test("The public API works from another module")
    func publicAPI() async {
        let remote = PublicUsage.makeRemote()
        #expect(remote.selectionMode == .coreBluetooth)
        #expect(PublicUsage.label(for: remote.connectionState) == "Not connected")
        #expect(PublicUsage.label(for: .buttonPressed) == "Down")
        #expect(await PublicUsage.buzz(remote) == "No remote has been selected.")
        #expect(throws: XRCError.self) { try XRCVibration(duration: .seconds(3)) }
    }

    @Test("The haptics examples build and behave from another module")
    func haptics() async throws {
        let remote = PublicUsage.makeRemote()
        let (two, knock) = try HapticsSnippets.custom()
        #expect(two.duration == .nominal(.milliseconds(600)))
        #expect(knock.duration == .atLeast(.milliseconds(550)))
        #expect(await HapticsSnippets.play(.confirmation, on: remote) == "No remote has been selected.")
        #expect(HapticsSnippets.capabilities(remote) == [false, false, false, false, false])
        #expect(!remote.haptics.isPlaying)
        #expect(throws: XRCError.self) { try XRCHapticEffect(number: 118) }
        #expect(throws: XRCError.self) { try XRCHapticPattern([.vibrate(for: .milliseconds(30))]) }
        #expect(remote.availability == .notStarted)
    }
}
