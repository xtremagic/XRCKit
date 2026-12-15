import Testing
import ExtensionClient
import PublicClient
import XRCKit

@MainActor
@Suite("Client package")
struct ExtensionClientTests {
    @Test("An add-on from another package installs through the extension point")
    func installAcrossPackages() async {
        let remote = PublicUsage.makeRemote()
        let addOn = DemoAddOn.installed(on: remote)
        #expect(DemoAddOn.installed(on: remote) === addOn)
        #expect(!addOn.isAttached)
        await #expect(throws: XRCError.notConnected) { try await addOn.readSomething() }
        // Installing touched nothing: Bluetooth is still unused.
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
