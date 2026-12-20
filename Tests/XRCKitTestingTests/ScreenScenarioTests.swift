import Foundation
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Suite("Virtual remotes: screen")
struct ScreenScenarioTests {
    static let pattern = XRCScreenImage { x, y in (x + y) % 3 == 0 || x < 8 }
    static let other = XRCScreenImage { x, _ in x >= 64 }

    @Test("A text is known as text, with its suits; its pixels are not")
    func text() async throws {
        let (_, virtual, remote) = try await connectedRemote()
        try await remote.screen.show(XRCScreenText("10♣\nQ♦"))
        #expect(virtual.screen.content == .text("10{C}\nQ{D}"))
        #expect(virtual.screen.content.readableText == "10♣\nQ♦")
        #expect(virtual.screen.content.pixels == nil)
    }

    @Test("An image is known pixel for pixel; clearing blanks the screen")
    func image() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        try await remote.screen.show(Self.pattern)
        #expect(virtual.screen.content == .image(Self.pattern))
        #expect(virtual.screen.content.pixels == Self.pattern)
        #expect(virtual.screen.receivedImageByteCount == 0)
        await simulator.advance(by: ms(200))
        try await remote.screen.clear()
        #expect(virtual.screen.content == .blank)
        #expect(virtual.screen.previousContent == .image(Self.pattern))
    }

    @Test("A transfer in progress is visible on both sides")
    func transferInProgress() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.faults.writeResponseDelay = ms(50)
        let sending = Task { try await remote.screen.show(Self.pattern) }
        await simulator.advance(by: ms(120))
        // The reset, then two packets of 182 bytes reached the remote; nothing is drawn yet.
        #expect(virtual.screen.receivedImageByteCount == 364)
        #expect(remote.screen.transfer?.acknowledgedByteCount == 182)
        #expect(virtual.screen.content == .blank)
        await simulator.advance(by: .seconds(1))
        try await sending.value
        #expect(virtual.screen.content == .image(Self.pattern))
    }

    @Test("A disconnection midway: nothing is drawn, the remote empties its buffer, the next image is whole")
    func disconnectionMidway() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.faults.writeResponseDelay = ms(50)
        let sending = Task { try await remote.screen.show(Self.pattern) }
        await simulator.advance(by: ms(120))
        virtual.leaveRange()
        await simulator.settle()
        await #expect(throws: XRCError.notConnected) { try await sending.value }
        #expect(virtual.screen.receivedImageByteCount == 0)
        #expect(virtual.screen.content == .blank)
        virtual.faults.writeResponseDelay = .zero
        virtual.returnToRange()
        await simulator.advance(by: .seconds(1))
        try await remote.screen.show(Self.other)
        #expect(virtual.screen.content == .image(Self.other))
    }

    @Test("An app relaunched while the remote kept half an image: the next image is still whole")
    func relaunchWithHalfImage() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote()
        // Another app keeps its own connection: the remote doesn't see this app go, and keeps its buffer.
        virtual.faults.linkHeldByAnotherApp = true
        virtual.faults.writeResponseDelay = ms(50)
        var first: XRCRemote? = try await simulator.makeRemote(connectedTo: virtual)
        let sending = Task { [first] in try await first?.screen.show(Self.pattern) }
        await simulator.advance(by: ms(120))
        first?.disconnect()
        await simulator.settle()
        await #expect(throws: XRCError.notConnected) { try await sending.value }
        first = nil
        #expect(virtual.screen.receivedImageByteCount == 364)

        virtual.faults.writeResponseDelay = .zero
        let relaunched = simulator.makeRemote()
        relaunched.start()
        await simulator.settle()
        try await relaunched.screen.show(Self.other)
        // Without a reset, the 364 bytes left would shift the image.
        #expect(virtual.screen.content == .image(Self.other))
    }

    @Test("A refused reset: the image is sent anyway when the buffer's state is unknown")
    func refusedReset() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.faults.refusesEmptyWrites = true
        try await remote.screen.show(Self.pattern)
        #expect(virtual.screen.content == .image(Self.pattern))
        #expect(virtual.refusals.map(\.command) == ["screen image"])
        // The buffer's state is still unknown: the next image tries a reset again.
        try await simulator.run { try await remote.screen.show(Self.other) }
        #expect(virtual.screen.content == .image(Self.other))
        #expect(virtual.refusals.map(\.command) == ["screen image", "screen image"])
    }

    @Test("An empty write left unanswered fails one image, not the next ones")
    func unansweredReset() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.faults.ignoresEmptyWrites = true
        let start = simulator.now
        await #expect(throws: XRCError.timedOut) {
            try await simulator.run { try await remote.screen.show(Self.pattern) }
        }
        #expect(simulator.now - start >= .seconds(10))
        #expect(virtual.screen.content == .blank)
        try await simulator.run { try await remote.waitUntilConnected(timeout: .seconds(30)) }
        try await simulator.run { try await remote.screen.show(Self.pattern) }
        #expect(virtual.screen.content == .image(Self.pattern))
    }

    @Test("A restart of the remote blanks its screen and empties its buffer")
    func restart() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        try await remote.screen.show(Self.pattern)
        virtual.restart()
        await simulator.settle()
        #expect(virtual.screen.content == .blank)
        #expect(remote.connectionState == .connected)
        await simulator.advance(by: ms(200))
        try await remote.screen.show(Self.other)
        #expect(virtual.screen.content == .image(Self.other))
    }

    @Test("The first 2.1 build has no image characteristic: images are unsupported")
    func missingCapability() async throws {
        let (_, virtual, remote) = try await connectedRemote(firmware: .v2_1_firstBuild)
        #expect(!remote.screen.supportsImages)
        #expect(remote.screen.supportsText)
        await #expect(throws: XRCError.unsupported(.screenImage)) { try await remote.screen.show(Self.pattern) }
        #expect(virtual.screen.history.isEmpty)
    }
}
