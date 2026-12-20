import Foundation
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Suite("Virtual remotes: haptics")
struct HapticScenarioTests {
    @Test("A vibration is decoded as the firmware plays it; its length is known; its end is reported")
    func vibration() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        try await remote.vibrate(XRCVibration(strength: .strong, duration: ms(1500)))
        let playback = try #require(virtual.currentPlayback)
        // 1500 ms takes two bytes (1280 + 220 ms); the firmware adds a 20 ms step at the end.
        #expect(playback.content == .vibration([.init(strength: 3, duration: ms(1280)), .init(strength: 3, duration: ms(220))]))
        #expect(playback.length == .known(ms(1520)))
        #expect(remote.isVibrating && virtual.isVibrating)
        await simulator.advance(by: ms(1519))
        #expect(remote.isVibrating)
        await simulator.advance(by: ms(1))
        #expect(!remote.isVibrating && !virtual.isVibrating)
        #expect(virtual.playbacks.last?.end == .finished)
        #expect(remote.haptics.lastPlayback?.end == .reported)
    }

    @Test("Library effects: a documented length is known, others are estimated")
    func effects() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        try await remote.haptics.play(XRCHapticPattern(effects: [.effect(.alert750ms)]))   // effect 15, 750 ms
        #expect(virtual.currentPlayback?.content == .effects([.effect(15)]))
        #expect(virtual.currentPlayback?.length == .known(ms(750)))
        await simulator.advance(by: ms(750))
        #expect(!remote.isVibrating)
        virtual.undocumentedEffectDuration = ms(60)
        try await remote.haptics.play(XRCHapticPattern(effects: [.effect(.buzz), .wait(ms(100)), .effect(.buzz)]))
        let error = try #require(virtual.currentPlayback)
        #expect(error.content == .effects([.effect(XRCHapticEffect.buzz.number), .wait(ms(100)), .effect(XRCHapticEffect.buzz.number)]))
        #expect(error.length == .estimated(ms(220)))
        await simulator.advance(by: ms(220))
        #expect(!remote.isVibrating)
    }

    @Test("A remote that doesn't report the end: XRCKit estimates it")
    func hiddenEnd() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.faults.hidesPlaybackEnd = true
        try await remote.vibrate(.long)
        await simulator.advance(by: .seconds(5))
        #expect(!virtual.isVibrating)
        #expect(!remote.isVibrating)
        #expect(remote.haptics.lastPlayback?.end != .reported)
    }

    @Test("Firmware 2.1.2 plays a command received during a vibration after it")
    func queuedDuringVibration() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote()
        var other = XRCConfiguration()
        other.selectionKey = "other app"
        let first = try await simulator.makeRemote(connectedTo: virtual)
        let second = try await simulator.makeRemote(connectedTo: virtual, configuration: other)
        #expect(virtual.connectionCount == 2)
        try await first.vibrate(.long)       // 620 ms
        await simulator.advance(by: ms(100))
        try await second.vibrate(.short)     // 100 ms, held by the firmware's loop
        #expect(virtual.playbacks.count == 1)
        await simulator.advance(by: ms(520))
        #expect(virtual.playbacks.count == 2)
        #expect(virtual.currentPlayback?.startedAt == virtual.playbacks[0].endedAt)
        await simulator.advance(by: ms(100))
        #expect(!virtual.isVibrating)
    }

    @Test("Refused, busy, unanswered: the app gets the error, the remote records it")
    func refusals() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.faults.refusesCommands = .busy
        await #expect(throws: XRCError.busy) { try await remote.vibrate() }
        #expect(virtual.refusals.map(\.command) == ["vibration"])
        #expect(virtual.playbacks.isEmpty)
        virtual.faults.refusesCommands = nil
        virtual.faults.withholdsWriteResponses = true
        let start = simulator.now
        await #expect(throws: XRCError.timedOut) { try await simulator.run { try await remote.vibrate() } }
        #expect(simulator.now - start == .seconds(10))
        // Like Core Bluetooth in XRCKit, an operation without an answer drops the connection; XRCKit
        // reconnects.
        virtual.faults.withholdsWriteResponses = false
        await simulator.settle()
        #expect(remote.connectionState == .connected)
        #expect(remote.lastDisconnection?.reason == .connectionLost)
    }

    @Test("A disconnection during a playback interrupts it for the app")
    func interrupted() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        try await remote.vibrate(.long)
        virtual.leaveRange()
        await simulator.settle()
        #expect(!remote.isVibrating)
        #expect(virtual.playbacks.last?.end == .interrupted)
    }

    @Test("identify() runs in virtual time: three pulses, then the name is cleared")
    func identify() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        try await simulator.run { try await remote.identify() }
        #expect(virtual.playbacks.count == 3)
        #expect(virtual.screen.content.readableText == "XRC")
        await simulator.advance(by: .seconds(5))
        #expect(virtual.screen.content == .blank)
    }
}
