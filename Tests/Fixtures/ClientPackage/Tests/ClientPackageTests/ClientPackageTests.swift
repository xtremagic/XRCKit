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
        await #expect(throws: XRCError.noSelection) { try await tool.writeInPackets(Data([1]), to: UUID()) }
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

    @Test("The screen image examples build and behave from another module")
    func screenImages() async throws {
        let remote = PublicUsage.makeRemote()
        let frame = try ScreenImageSnippets.pixels(bitmapData: Data(repeating: 0, count: 1024))[0]
        #expect(frame.litPixelCount == 2 * 128 + 2 * 62)
        #expect(await ScreenImageSnippets.show(frame, on: remote) == "No remote has been selected.")
        await #expect(throws: XRCError.self) { try await ScreenImageSnippets.photo(Data(), on: remote) }
        #expect(throws: XRCError.self) { try ScreenImageSnippets.pixels(bitmapData: Data()) }
        #expect(!remote.screen.supportsImages)
        #expect(remote.screen.transfer == nil)
        #expect(remote.availability == .notStarted)
    }
}
