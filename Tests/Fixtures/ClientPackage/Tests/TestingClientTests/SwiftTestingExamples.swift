import Testing
import TestingClient
import XRCKit
import XRCKitTesting

// 13. Swift Testing: app logic tested with a virtual remote.
@MainActor
@Suite("Card reveal")
struct CardRevealTests {
    @Test("A double tap shows the card and confirms with a vibration")
    func doubleTapRevealsTheCard() async throws {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        let reveal = CardReveal(remote: remote, card: try XRCScreenText("Q♥"))
        reveal.start()
        await simulator.settle()

        virtualRemote.doubleTap()
        await simulator.advance(by: .milliseconds(500))

        #expect(virtualRemote.screen.content.readableText == "Q♥")
        #expect(virtualRemote.playbacks.count == 1)
        #expect(reveal.revealCount == 1)
        reveal.stop()
    }

    @Test("A single tap reveals nothing")
    func singleTapDoesNothing() async throws {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        let reveal = CardReveal(remote: remote, card: try XRCScreenText("Q♥"))
        reveal.start()
        await simulator.settle()

        virtualRemote.tap()
        await simulator.advance(by: .seconds(1))

        #expect(virtualRemote.screen.content == .blank)
        #expect(reveal.revealCount == 0)
        reveal.stop()
    }

    @Test("A busy remote: the error reaches the app")
    func busyRemote() async throws {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        let reveal = CardReveal(remote: remote, card: try XRCScreenText("Q♥"))
        reveal.start()
        await simulator.settle()

        virtualRemote.faults.refusesCommands = .busy
        virtualRemote.doubleTap()
        await simulator.advance(by: .milliseconds(500))

        #expect(reveal.lastError == .busy)
        #expect(reveal.revealCount == 0)
        reveal.stop()
    }
}

@MainActor
@Suite("Documentation examples")
struct DocumentationExampleTests {
    @Test func create() {
        let (simulator, virtualRemote) = TestingSnippets.createVirtualRemote()
        #expect(simulator.remotes.map(\.id) == [virtualRemote.id])
    }

    @Test func connect() async throws {
        #expect(try await TestingSnippets.connectWithoutHardware() == .connected)
    }

    @Test func press() async throws {
        #expect(try await TestingSnippets.pressTheButton() == [.buttonPressed, .buttonReleased])
    }

    @Test func doubleTap() async throws {
        #expect(try await TestingSnippets.doubleTap() == .doubleTap)
    }

    @Test func magnet() async throws {
        #expect(try await TestingSnippets.magnet() == true)
    }

    @Test func orientation() async throws {
        #expect(try await TestingSnippets.orientation() == .rightSideUp)
    }

    @Test func vibration() async throws {
        let (length, vibrating) = try await TestingSnippets.checkVibration()
        #expect(length == .known(.milliseconds(420)))
        #expect(!vibrating)
    }

    @Test func screen() async throws {
        let (text, pixels) = try await TestingSnippets.checkScreen()
        #expect(text == "A♠")
        #expect(pixels == XRCScreenImage { x, y in (x / 8 + y / 8).isMultiple(of: 2) })
    }

    @Test func reconnection() async throws {
        #expect(try await TestingSnippets.disconnectAndReconnect() == [.waitingForRemote, .connected, .idle, .connected])
    }

    @Test func error() async throws {
        #expect(try await TestingSnippets.simulateAnError() == .busy)
    }

    @Test func clock() async throws {
        let elapsed = try await TestingSnippets.virtualClock()
        #expect(elapsed >= .seconds(10) && elapsed < .seconds(15))
    }

    @Test func severalRemotes() async throws {
        let (left, right) = try await TestingSnippets.severalRemotes()
        #expect(left == "2.1.2")
        #expect(right == "2.2.0")
    }

    @Test("Simulators are independent: tests can run in parallel")
    func independence() async throws {
        let a = XRCSimulator()
        let b = XRCSimulator()
        a.addRemote()
        a.availability = .poweredOff
        #expect(b.remotes.isEmpty)
        #expect(b.availability == .poweredOn)
    }
}
