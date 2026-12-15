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
}
