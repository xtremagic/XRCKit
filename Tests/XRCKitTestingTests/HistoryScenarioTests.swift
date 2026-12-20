import Foundation
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Suite("Virtual remotes: clearing the history")
struct HistoryScenarioTests {
    static let pattern = XRCScreenImage { x, y in (x + y) % 3 == 0 || x < 8 }

    @Test("Clearing the history forgets the records, never the state")
    func recordsOnly() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let events = Recorder(remote.events())
        await simulator.settle()
        // Records: a refused command, an ended playback, two screen contents.
        virtual.faults.refusesCommands = .busy
        _ = try? await simulator.run { try await remote.vibrate() }
        virtual.faults.refusesCommands = nil
        try await simulator.run { try await remote.vibrate(XRCVibration(strength: .light, duration: ms(100))) }
        await simulator.advance(by: ms(200))
        try await simulator.run { try await remote.screen.show(XRCScreenText("A")) }
        await simulator.advance(by: ms(300))
        try await simulator.run { try await remote.screen.show(XRCScreenText("B")) }
        await simulator.advance(by: ms(300))
        // State: the button held, a vibration playing.
        virtual.pressButton()
        await simulator.settle()
        try await remote.vibrate(XRCVibration(strength: .strong, duration: ms(1000)))
        #expect(!virtual.refusals.isEmpty)
        #expect(virtual.playbacks.count == 2)
        #expect(virtual.screen.history.count == 2)
        let playing = try #require(virtual.currentPlayback)
        let connections = virtual.connectionCount

        simulator.clearHistory()

        // The records are gone...
        #expect(virtual.refusals.isEmpty)
        #expect(virtual.playbacks == [playing])
        #expect(virtual.screen.history == [.text("B")])
        #expect(virtual.screen.previousContent == nil)
        // ...the state isn't.
        #expect(virtual.currentPlayback == playing)
        #expect(virtual.isVibrating && remote.isVibrating)
        #expect(virtual.screen.content == .text("B"))
        #expect(virtual.isButtonPressed && remote.isButtonPressed == true)
        #expect(virtual.isConnected && virtual.connectionCount == connections)
        #expect(remote.connectionState == .connected)

        // The playback in progress ends as it would have, and records start again.
        await simulator.advance(by: ms(1100))
        #expect(!remote.isVibrating)
        #expect(virtual.playbacks.count == 1 && virtual.playbacks.last?.end == .finished)
        #expect(remote.haptics.lastPlayback?.end == .reported)
        try await simulator.run { try await remote.screen.show(XRCScreenText("C")) }
        #expect(virtual.screen.history == [.text("B"), .text("C")])
        virtual.releaseButton()
        await simulator.settle()
        #expect(events.kinds.last == .buttonReleased)
        events.cancel()
    }

    @Test("Clearing during an image transfer keeps the bytes received; the image is drawn whole")
    func imageInProgress() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.faults.writeResponseDelay = ms(50)
        let sending = Task { try await remote.screen.show(Self.pattern) }
        await simulator.advance(by: ms(120))
        #expect(virtual.screen.receivedImageByteCount == 364)
        virtual.clearHistory()
        #expect(virtual.screen.receivedImageByteCount == 364)
        await simulator.advance(by: .seconds(1))
        try await sending.value
        #expect(virtual.screen.content == .image(Self.pattern))
        #expect(virtual.screen.history == [.image(Self.pattern)])
    }
}
