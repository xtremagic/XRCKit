import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

/// Images sent to a simulated remote whose Screen Image characteristic behaves like firmware 2.1.2's
/// (`SimulatedRemote.imageBuffer`): what reaches the remote, in which writes, and what it would draw.
@MainActor
@Suite("Screen image transfers")
struct ScreenImageTransferTests {
    private func connected(_ firmware: SimulatedFirmware = .legacy212) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: firmware)
        let h = Harness(world: world)
        h.remote.identifyPulseInterval = .milliseconds(5)
        h.remote.identifyDisplayDuration = .milliseconds(30)
        try await h.select(a)
        return (h, a)
    }

    /// An image whose every byte differs from its neighbours', so that a shifted or dropped packet shows.
    private static let pattern = try! XRCScreenImage(bitmap: Data((0..<1024).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 256) }))
    private static let other = XRCScreenImage { x, y in (x / 4 + y / 4) % 2 == 0 }

    private func show(_ image: XRCScreenImage, on remote: XRCRemote) -> Task<XRCError?, Never> {
        Task { @MainActor () -> XRCError? in
            do throws(XRCError) { try await remote.screen.show(image); return nil } catch { return error }
        }
    }

    private func show(_ text: XRCScreenText, on remote: XRCRemote) -> Task<XRCError?, Never> {
        Task { @MainActor () -> XRCError? in
            do throws(XRCError) { try await remote.screen.show(text); return nil } catch { return error }
        }
    }

    private func imageWriteLengths(_ a: SimulatedRemote) -> [Int] { a.imageWrites.map(\.count) }

    @Test("An image is sent in order, in packets the connection carries, on 2.1.2 and 2.2 alike",
          arguments: [SimulatedFirmware.legacy212, .v22()])
    func fullTransfer(firmware: SimulatedFirmware) async throws {
        let (h, a) = try await connected(firmware)
        #expect(h.remote.screen.supportsImages)
        try await h.remote.screen.show(Self.pattern)
        // 185-byte MTU: 182 bytes a packet, after a reset: a new XRCRemote doesn't know what the remote's
        // buffer holds.
        #expect(imageWriteLengths(a) == [0, 182, 182, 182, 182, 182, 114])
        #expect(a.drawnImages == [Self.pattern.bitmap])
        #expect(Data(a.imageWrites.joined()) == Self.pattern.bitmap)
        #expect(h.remote.screen.lastContent == .image(Self.pattern))
        #expect(h.remote.screen.transfer == nil)
        #expect(h.remote.lastScreenText == nil)
        // The buffer is now known to be empty: no reset before the next image.
        await h.advance(.milliseconds(200))
        try await h.remote.screen.show(Self.other)
        #expect(imageWriteLengths(a).count == 7 + 6)
    }

    @Test("After an app relaunch, the first image starts with a reset: the remote kept an incomplete buffer")
    func relaunchAfterInterruptedTransfer() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy212)
        a.linkHeldByAnotherApp = true   // the remote doesn't see the app go
        var first: Harness? = Harness(world: world)
        try await first!.select(a)
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: first!.remote)
        await world.settle()
        for _ in 0..<3 { a.releaseHeldWrite(); await world.settle() }   // reset, then 364 bytes
        first!.remote.disconnect()
        await world.settle()
        a.releaseHeldWrite()
        await world.settle()
        #expect(await sending.value == .notConnected)
        first = nil
        #expect(a.screen.receivedImageByteCount == 364)
        // The relaunched app knows nothing of it.
        a.holdsWrites = []
        let second = Harness(world: world, store: MemoryStore(XRCRemoteIdentity(a)))
        second.remote.start()
        await world.settle()
        #expect(second.remote.connectionState == .connected)
        try await second.remote.screen.show(Self.other)
        #expect(a.drawnImages == [Self.other.bitmap])
        #expect(a.screen.content == .image(Self.other))
    }

    @Test("The packet length follows the connection: 20 bytes at the smallest MTU, 512 at most",
          arguments: [(20, 52), (100, 11), (244, 5), (600, 2)])
    func packetLength(_ length: Int, _ writes: Int) async throws {
        let (h, a) = try await connected()
        a.maximumWriteLength = length
        try await h.remote.screen.show(Self.pattern)
        #expect(a.imageWrites.count == writes + 1)   // the first image of an XRCRemote starts with a reset
        #expect(a.imageWrites.allSatisfy { $0.count <= min(length, 512) })
        #expect(a.drawnImages == [Self.pattern.bitmap])
    }

    @Test("Refused by a remote without images: first 2.1 build, or 2.2 without the capability")
    func unsupported() async throws {
        for firmware in [SimulatedFirmware.legacy(version: nil),
                         .v22(features: SimulatedFirmware.allFeatures & ~CapabilitiesRecord.screenImage)] {
            let (h, a) = try await connected(firmware)
            #expect(!h.remote.screen.supportsImages)
            await #expect(throws: XRCError.unsupported(.screenImage)) { try await h.remote.screen.show(Self.pattern) }
            #expect(a.imageWrites.isEmpty)
        }
        let h = Harness(world: SimulatedWorld())
        await #expect(throws: XRCError.noSelection) { try await h.remote.screen.show(Self.pattern) }
    }

    @Test("The transfer is observable: acknowledged bytes grow write by write, then it ends")
    func progress() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        let transfer = try #require(h.remote.screen.transfer)
        #expect(transfer.image == Self.pattern && transfer.packetLength == 182 && transfer.writeCount == 7)
        #expect(transfer.acknowledgedByteCount == 0 && transfer.progress == 0)
        #expect(h.remote.screen.lastContent == nil)
        var seen: [Int] = []
        while a.heldWriteCount > 0 {
            a.releaseHeldWrite()
            await h.settle()
            if let count = h.remote.screen.transfer?.acknowledgedByteCount { seen.append(count) }
        }
        #expect(seen == [0, 182, 364, 546, 728, 910])   // the reset carries no byte
        #expect(await sending.value == nil)
        #expect(h.remote.screen.transfer == nil)
        #expect(h.remote.screen.lastContent == .image(Self.pattern))
    }

    @Test("Cancelled midway: no more writes, nothing drawn; the next image starts with a reset")
    func cancelledMidway() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        sending.cancel()
        await h.settle()
        a.releaseHeldWrite()   // the write in flight when the task was cancelled completes
        await h.settle()
        #expect(await sending.value == .cancelled)
        #expect(a.heldWriteCount == 0)
        #expect(imageWriteLengths(a) == [0, 182, 182])
        #expect(a.drawnImages.isEmpty)
        #expect(h.remote.screen.transfer == nil && h.remote.screen.lastContent == nil)
        a.holdsWrites = []
        await h.advance(.milliseconds(200))
        try await h.remote.screen.show(Self.other)
        #expect(imageWriteLengths(a) == [0, 182, 182, 0, 182, 182, 182, 182, 182, 114])
        #expect(a.drawnImages == [Self.other.bitmap])
    }

    @Test("Without the reset, a stopped transfer would make the remote lose the next image and garble the one after")
    func resetIsNeeded() async throws {
        let (_, a) = try await connected()
        // What firmware 2.1.2 does with a stopped transfer followed by images sent without the reset.
        a.received(Self.pattern.bitmap.prefix(364), on: GATT.screenImage)
        let packets = ScreenImageCodec.packets(Self.other.bitmap, packetLength: 182, reset: false)
        for packet in packets { a.received(packet, on: GATT.screenImage) }
        #expect(a.drawnImages.isEmpty)        // the 5th packet overflowed: dropped, buffer restarted
        for packet in packets { a.received(packet, on: GATT.screenImage) }
        #expect(a.drawnImages.count == 1)
        #expect(a.drawnImages.first != Self.other.bitmap)
    }

    @Test("Cancelled while waiting for its turn: nothing is sent")
    func cancelledWhileWaiting() async throws {
        let (h, a) = try await connected()
        try await h.remote.screen.show(XRCScreenText("A"))
        let waiting = show(Self.pattern, on: h.remote)
        await h.settle()
        #expect(h.remote.screen.pending == .image(Self.pattern))
        waiting.cancel()
        #expect(await waiting.value == .cancelled)
        #expect(h.remote.screen.pending == nil)
        await h.advance(.milliseconds(400))
        #expect(a.imageWrites.isEmpty)
    }

    @Test("A disconnection midway fails the transfer; after reconnection nothing is replayed")
    func disconnectionMidway() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        let waiting = show(try XRCScreenText("B"), on: h.remote)
        await h.settle()
        a.releaseHeldWrite()   // the reset
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        a.leaveRange()
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        #expect(await sending.value == .notConnected)
        #expect(await waiting.value == .notConnected)
        #expect(a.drawnImages.isEmpty)
        #expect(h.remote.screen.transfer == nil && h.remote.screen.pending == nil)
        a.holdsWrites = []
        a.returnToRange()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        await h.advance(.seconds(2))
        #expect(imageWriteLengths(a) == [0, 182])
        #expect(a.screenTextWrites.isEmpty)
        // The connection's end doesn't prove the remote's link dropped: the next image still starts with
        // a reset, harmless when the remote already emptied its buffer.
        try await h.remote.screen.show(Self.other)
        #expect(imageWriteLengths(a) == [0, 182, 0, 182, 182, 182, 182, 182, 114])
        #expect(a.drawnImages == [Self.other.bitmap])
        // A complete transfer clears the mark.
        await h.advance(.milliseconds(200))
        try await h.remote.screen.show(Self.pattern)
        #expect(imageWriteLengths(a).count == 9 + 6)
    }

    @Test("A link kept up by another app keeps the incomplete buffer: the next image starts with a reset")
    func linkHeldByAnotherApp() async throws {
        let (h, a) = try await connected()
        a.linkHeldByAnotherApp = true
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        h.remote.disconnect()
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        #expect(await sending.value == .notConnected)
        a.holdsWrites = []
        h.remote.start()
        await h.settle()
        #expect(h.remote.connectionState == .connected)
        await h.advance(.seconds(2))
        try await h.remote.screen.show(Self.other)
        #expect(a.drawnImages == [Self.other.bitmap])
    }

    @Test("A maintenance image write during the last packet keeps the mark")
    func maintenanceDuringLastPacket() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        for _ in 0..<6 { a.releaseHeldWrite(); await h.settle() }   // the reset and five packets
        #expect(a.heldWriteCount == 1)
        // The last packet is in flight when a maintenance session writes to the image buffer.
        let session = try await h.remote.beginMaintenanceSession()
        let writing = Task { try await session.write(Data(repeating: 0xFF, count: 10), to: GATT.screenImage) }
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        try await writing.value
        #expect(await sending.value == nil)
        session.end()
        a.holdsWrites = []
        await h.advance(.milliseconds(200))
        try await h.remote.screen.show(Self.other)
        #expect(imageWriteLengths(a).suffix(7) == [0, 182, 182, 182, 182, 182, 114])
        #expect(a.drawnImages.last == Self.other.bitmap)
    }

    @Test("A refused write ends the transfer with its error; the next image starts with a reset")
    func writeError() async throws {
        let (h, a) = try await connected()
        var count = 0
        a.afterWrite = { attribute in
            guard attribute == GATT.screenImage else { return }
            count += 1
            if count == 2 { a.nextWriteError = .communicationFailed("ATT error 14") }
        }
        await #expect(throws: XRCError.communicationFailed("ATT error 14")) {
            try await h.remote.screen.show(Self.pattern)
        }
        #expect(imageWriteLengths(a) == [0, 182])
        #expect(h.remote.screen.lastContent == nil)
        a.afterWrite = nil
        await h.advance(.milliseconds(200))
        try await h.remote.screen.show(Self.pattern)
        #expect(imageWriteLengths(a).prefix(3) == [0, 182, 0])
        #expect(a.drawnImages == [Self.pattern.bitmap])
    }

    @Test("A text or a clear requested during a transfer waits for its end and the spacing")
    func textDuringTransfer() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        let text = show(try XRCScreenText("7♥"), on: h.remote)
        await h.settle()
        let clear = Task { @MainActor () -> XRCError? in
            do throws(XRCError) { try await h.remote.screen.clear(); return nil } catch { return error }
        }
        await h.settle()
        #expect(await text.value == .superseded)   // the latest request wins
        while a.heldWriteCount > 0 { a.releaseHeldWrite(); await h.settle() }
        #expect(await sending.value == nil)
        #expect(a.drawnImages == [Self.pattern.bitmap])
        #expect(a.screenTextWrites.isEmpty)
        await h.advance(.milliseconds(199))
        #expect(a.screenTextWrites.isEmpty)
        await h.advance(.milliseconds(1))
        #expect(await clear.value == nil)
        #expect(a.screenTextWrites == [Data(" ".utf8)])
        #expect(h.remote.screen.lastContent == .text(.blank))
        #expect(h.remote.lastScreenText == .blank)
    }

    @Test("Images follow each other 200 ms apart; a waiting image is replaced by a newer one")
    func successiveImages() async throws {
        let (h, a) = try await connected()
        try await h.remote.screen.show(Self.pattern)
        let second = show(Self.other, on: h.remote)
        await h.settle()
        let third = show(Self.pattern.inverted(), on: h.remote)
        await h.settle()
        #expect(await second.value == .superseded)
        #expect(a.drawnImages.count == 1)
        await h.advance(.milliseconds(200))
        #expect(await third.value == nil)
        #expect(a.drawnImages == [Self.pattern.bitmap, Self.pattern.inverted().bitmap])
        #expect(a.imageWrites.count == 13)   // the first image's reset; none between complete images
    }

    @Test("An image waits for the end of a vibration requested through XRCKit")
    func vibrationHoldsImage() async throws {
        let (h, a) = try await connected()
        try await h.remote.vibrate(XRCVibration(duration: .milliseconds(500)))
        let sending = show(Self.pattern, on: h.remote)
        await h.advance(.milliseconds(600))
        #expect(a.imageWrites.isEmpty)
        a.finishVibration()
        await h.settle()
        #expect(await sending.value == nil)
        #expect(a.drawnImages == [Self.pattern.bitmap])
    }

    @Test("A vibration requested during a transfer is sent at once; the transfer goes on")
    func vibrationDuringTransfer() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        try await h.remote.vibrate(XRCVibration(duration: .milliseconds(100)))
        #expect(a.hapticCommands.count == 1)
        while a.heldWriteCount > 0 { a.releaseHeldWrite(); await h.settle() }
        #expect(await sending.value == nil)
        #expect(a.drawnImages == [Self.pattern.bitmap])
    }

    @Test("A maintenance session stops a transfer between two writes; its image writes call for a reset")
    func maintenance() async throws {
        let (h, a) = try await connected()
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        let session = try await h.remote.beginMaintenanceSession()
        a.releaseHeldWrite()
        await h.settle()
        #expect(await sending.value == .busy)
        #expect(imageWriteLengths(a) == [0])
        await #expect(throws: XRCError.busy) { try await h.remote.screen.show(Self.other) }
        a.holdsWrites = []
        try await session.write(Data(repeating: 0xFF, count: 100), to: GATT.screenImage)
        #expect(h.remote.screen.lastContent == nil)
        session.end()
        await h.advance(.milliseconds(200))
        try await h.remote.screen.show(Self.other)
        #expect(imageWriteLengths(a) == [0, 100, 0, 182, 182, 182, 182, 182, 114])
        #expect(a.drawnImages == [Self.other.bitmap])
    }

    @Test("identify() during a transfer: its name shows, the image is still drawn, and it isn't cleared over")
    func identifyDuringTransfer() async throws {
        let (h, a) = try await connected()
        a.finishesVibrationsAutomatically = true
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h.remote)
        await h.settle()
        try await h.run { try await h.remote.identify() }
        while a.heldWriteCount > 0 { a.releaseHeldWrite(); await h.settle() }
        #expect(await sending.value == nil)
        #expect(a.drawnImages == [Self.pattern.bitmap])
        await h.advance(.milliseconds(300))
        #expect(a.screenTextWrites == [Data("XRC-0001".utf8)])
        #expect(h.remote.screen.lastContent == .image(Self.pattern))
    }

    @Test("A remote released during a transfer: the call ends, nothing leaks")
    func release() async throws {
        var h: Harness? = try await connected().0
        let a = try #require(h!.world.remotes.first)
        a.holdsWrites = [GATT.screenImage]
        let sending = show(Self.pattern, on: h!.remote)
        await h!.settle()
        weak let released = h!.remote
        h!.remote.disconnect()
        await h!.settle()
        a.releaseHeldWrite()
        await h!.settle()
        #expect(await sending.value == .notConnected)
        h = nil
        #expect(released == nil)
    }
}
