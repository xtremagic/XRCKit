import TestingClient
import XCTest
import XRCKit
import XRCKitTesting

// 14. XCTest: the same app logic, with XCTest.
@MainActor
final class CardRevealXCTests: XCTestCase {
    func testDoubleTapRevealsTheCard() async throws {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)
        let reveal = CardReveal(remote: remote, card: try XRCScreenText("Q♥"))
        reveal.start()
        await simulator.settle()

        virtualRemote.doubleTap()
        await simulator.advance(by: .milliseconds(500))

        XCTAssertEqual(virtualRemote.screen.content.readableText, "Q♥")
        XCTAssertEqual(reveal.revealCount, 1)
        reveal.stop()
    }

    func testOutOfRangeRemoteReconnects() async throws {
        let simulator = XRCSimulator()
        let virtualRemote = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtualRemote)

        virtualRemote.leaveRange()
        await simulator.settle()
        XCTAssertEqual(remote.connectionState, .waitingForRemote)
        virtualRemote.returnToRange()
        await simulator.settle()
        XCTAssertEqual(remote.connectionState, .connected)
    }
}
