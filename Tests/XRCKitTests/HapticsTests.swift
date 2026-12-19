import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

@MainActor
@Suite("Haptics")
struct HapticsTests {
    private func ms(_ value: Int) -> Duration { .milliseconds(value) }

    private func connected(_ firmware: SimulatedFirmware = .v22()) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: firmware)
        let h = Harness(world: world)
        h.remote.identifyPulseInterval = .milliseconds(5)
        h.remote.identifyDisplayDuration = .seconds(30)
        try await h.select(a)
        return (h, a)
    }

    private func play(_ pattern: XRCHapticPattern, on remote: XRCRemote) -> Task<XRCError?, Never> {
        Task { @MainActor in
            do throws(XRCError) { try await remote.haptics.play(pattern); return nil } catch { return error }
        }
    }

    private static let withoutEffects = SimulatedFirmware.v22(features: SimulatedFirmware.allFeatures & ~CapabilitiesRecord.hapticEffects)

    // MARK: Commands

    @Test("Library effects: always the whole sequence, then Play, never what the remote kept",
          arguments: [SimulatedFirmware.v22(), .legacy212])
    func effectsCommand(firmware: SimulatedFirmware) async throws {
        let (h, a) = try await connected(firmware)
        let pattern = try XRCHapticPattern(effects: [.effect(.strongClick), .wait(ms(120)), .effect(.sharpClick)])
        let playback = try await h.remote.haptics.play(pattern)
        #expect(a.hapticCommands == [.sequence(Data([1, 0x8C, 4, 0, 0, 0, 0, 0])), .play])
        a.finishVibration()
        await h.settle()
        // A shorter pattern after a longer one: the remote plays exactly it, not the end of the previous one.
        try await h.remote.haptics.play(.confirmation)
        #expect(a.playedSequences == [Data([1, 0x8C, 4, 0, 0, 0, 0, 0]), Data([1, 0, 0, 0, 0, 0, 0, 0])])
        #expect(playback.version == .effects)
        #expect(playback.pattern == pattern)
        #expect(playback.expectedDuration == .atLeast(ms(120)))
    }

    @Test("Vibration steps: one Free Haptic write, the final 20 ms pulse counted on 2.1.x")
    func vibrationCommand() async throws {
        let (h, a) = try await connected(.legacy212)
        let pattern = try XRCHapticPattern([.vibrate(.strong, for: ms(600)), .vibrate(.light, for: ms(100))])
        #expect(h.remote.haptics.expectedDuration(of: pattern) == .nominal(ms(720)))
        let playback = try await h.remote.haptics.play(pattern)
        #expect(a.hapticCommands == [.vibration([.init(level: 3, milliseconds: 600), .init(level: 1, milliseconds: 100)])])
        #expect(playback.version == .vibrationSteps)
        #expect(playback.expectedDuration == .nominal(ms(720)))
        #expect(h.remote.haptics.capabilities.finalPulse == ms(20))
    }

    @Test("Predefined patterns: library effects when the remote has them, vibration steps otherwise")
    func predefinedFallback() async throws {
        let (h, a) = try await connected(Self.withoutEffects)
        #expect(h.remote.haptics.supports(.confirmation))
        #expect(h.remote.haptics.supports(.warning))
        #expect(!h.remote.haptics.supports(.doublePulse))    // needs pauses or effects
        #expect(h.remote.haptics.version(of: .confirmation) == .vibrationSteps)
        #expect(h.remote.haptics.version(of: .doublePulse) == nil)
        #expect(XRCHapticPattern.confirmation.versions == [.effects, .vibrationSteps])
        #expect(XRCHapticPattern.shortPulse.versions == [.vibrationSteps, .effects])
        try await h.remote.haptics.play(.confirmation)
        #expect(a.hapticCommands == [.vibration([.init(level: 3, milliseconds: 40)])])
        #expect(h.remote.haptics.current?.version == .vibrationSteps)
        a.finishVibration()
        await h.settle()
        await #expect(throws: XRCError.unsupported(.hapticEffects)) { try await h.remote.haptics.play(.doublePulse) }
        #expect(a.hapticCommands.count == 1)
        // Pulses prefer their vibration steps, whose length is known.
        let (full, b) = try await connected(.legacy212)
        try await full.remote.haptics.play(.shortPulse)
        #expect(b.hapticCommands == [.vibration([.init(level: 2, milliseconds: 80)])])
        #expect(full.remote.haptics.supports(.doublePulse))
        #expect(full.remote.haptics.version(of: .confirmation) == .effects)
        #expect(full.remote.haptics.expectedDuration(of: .doublePulse) == .atLeast(.zero))
    }

    @Test("Pauses: refused without the capability, never approximated; real silences with it")
    func pauses() async throws {
        let paused = try XRCHapticPattern([.vibrate(for: ms(100)), .pause(ms(200)), .vibrate(for: ms(100))])
        for firmware in [SimulatedFirmware.legacy212, .v22()] {
            let (h, a) = try await connected(firmware)
            #expect(!h.remote.haptics.capabilities.silentPauses)
            #expect(!h.remote.haptics.supports(paused))
            #expect(h.remote.haptics.expectedDuration(of: paused) == nil)
            await #expect(throws: XRCError.unsupported(.vibrationPauses)) { try await h.remote.haptics.play(paused) }
            #expect(a.hapticCommands.isEmpty)
            #expect(!h.remote.isVibrating)
        }
        let (h, a) = try await connected(.v22WithPauses)
        #expect(h.remote.device?.capabilities.supports(.vibrationPauses) == true)
        #expect(h.remote.haptics.capabilities.silentPauses)
        #expect(h.remote.haptics.capabilities.finalPulse == nil)
        #expect(h.remote.haptics.expectedDuration(of: paused) == .nominal(ms(400)))
        try await h.remote.haptics.play(paused)
        #expect(a.hapticCommands == [.vibration([.init(level: 2, milliseconds: 100), .init(level: 0, milliseconds: 200),
                                                 .init(level: 2, milliseconds: 100)])])
    }

    @Test("Bit 13 without vibration is ignored")
    func pausesNeedVibration() async throws {
        let features = (SimulatedFirmware.allFeatures & ~CapabilitiesRecord.vibration) | CapabilitiesRecord.vibrationPauses
        let (h, _) = try await connected(.v22(features: features))
        #expect(h.remote.device?.capabilities.supports(.vibrationPauses) == false)
        #expect(!h.remote.haptics.capabilities.vibrations)
        await #expect(throws: XRCError.unsupported(.vibration)) { try await h.remote.vibrate() }
    }

    @Test("Before any connection: nothing is supported, nothing is sent")
    func beforeConnection() async throws {
        let h = Harness()
        #expect(h.remote.haptics.capabilities == .none)
        #expect(!h.remote.haptics.supports(.confirmation))
        #expect(h.remote.haptics.expectedDuration(of: .confirmation) == nil)
        await #expect(throws: XRCError.noSelection) { try await h.remote.haptics.play(.confirmation) }
        #expect(try await h.remote.haptics.waitUntilFinished() == nil)
    }

    // MARK: Playback end

    @Test("A playback lasts until the remote reports its end", arguments: [SimulatedFirmware.v22(), .legacy212])
    func reportedEnd(firmware: SimulatedFirmware) async throws {
        let (h, a) = try await connected(firmware)
        #expect(h.remote.haptics.capabilities.reportsPlaybackEnd)
        let playback = try await h.remote.haptics.play(.heartbeat)
        #expect(h.remote.haptics.isPlaying)
        #expect(h.remote.haptics.current == playback)
        let waiter = Task { @MainActor in try await h.remote.haptics.waitUntilFinished() }
        await h.advance(ms(1500))
        #expect(h.remote.isVibrating)
        a.finishVibration()
        await h.settle()
        let finished = try #require(try await waiter.value)
        #expect(finished.id == playback.id)
        #expect(finished.end == .reported)
        #expect(finished.endedAt != nil)
        #expect(h.remote.haptics.lastPlayback == finished)
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.current == nil)
    }

    @Test("An end reported before XRCKit recorded the start still ends the playback")
    func earlyReport() async throws {
        let (h, a) = try await connected(.legacy212)
        a.notifiesBeforeWriteReturns = true
        a.afterWrite = { attribute in if attribute == GATT.freeHaptic || attribute == GATT.playHaptic { a.finishVibration() } }
        // The report reaches XRCKit before the write returns: the playback ends as soon as it starts.
        let playback = try await h.remote.haptics.play(.vibration(.short))
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.lastPlayback?.id == playback.id)
        #expect(h.remote.haptics.lastPlayback?.end == .reported)
        // The same for identify(): its last report arrives before its last pulse is recorded.
        try await h.run { try await h.remote.identify() }
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.lastPlayback?.pattern == nil)
        #expect(h.remote.haptics.lastPlayback?.end == .reported)
    }

    @Test("A report during the sequence write isn't counted for the playback Play starts")
    func reportBeforePlay() async throws {
        let (h, a) = try await connected(.legacy212)
        a.notifiesBeforeWriteReturns = true
        // A report (of an earlier vibration) arrives while the sequence is written, before Play.
        a.afterWrite = { attribute in
            if attribute == GATT.hapticSequence { h.world.notify(from: a, attribute: GATT.playHaptic, value: Data([0])) }
        }
        try await h.remote.haptics.play(.confirmation)
        #expect(h.remote.isVibrating)
        a.afterWrite = nil
        a.finishVibration()
        await h.settle()
        #expect(h.remote.haptics.lastPlayback?.end == .reported)
    }

    @Test("A lost report: the next playbacks still end when the remote reports them")
    func lostReport() async throws {
        let (h, a) = try await connected(.legacy212)
        try await h.remote.haptics.play(.vibration(.long))
        await h.advance(.seconds(2))
        #expect(h.remote.haptics.lastPlayback?.end == .notReported)
        // The report of the first playback never comes. The next one starts at once, and its own report,
        // which arrives once it could have ended, ends it.
        for _ in 0..<3 {
            try await h.remote.haptics.play(.vibration(.short))
            await h.advance(ms(100))
            a.finishVibration()
            await h.settle()
            #expect(!h.remote.isVibrating)
            #expect(h.remote.haptics.lastPlayback?.end == .reported)
        }
    }

    @Test("No report before the time limit: XRCKit stops waiting, says so, and plays again")
    func timeLimit() async throws {
        let (h, a) = try await connected(.legacy212)
        let playback = try await h.remote.haptics.play(.vibration(.long))
        // 600 ms, the 20 ms final pulse, the margin.
        #expect(playback.deadline - playback.startedAt == ms(1620))
        await h.advance(ms(1619))
        #expect(h.remote.isVibrating)
        await h.advance(ms(1))
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.lastPlayback?.end == .notReported)
        // The late report doesn't end the next playback early.
        try await h.remote.vibrate(.short)
        a.finishVibration()
        await h.settle()
        #expect(h.remote.isVibrating)
        a.finishVibration()
        await h.settle()
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.lastPlayback?.end == .reported)
    }

    @Test("Effects of unknown length get an allowance in the time limit")
    func unknownEffectsAllowance() async throws {
        let (h, _) = try await connected()
        h.remote.haptics.unknownEffectAllowance = .seconds(2)
        h.remote.haptics.endMargin = .seconds(1)
        let playback = try await h.remote.haptics.play(.heartbeat)   // 4 clicks, 740 ms of waits
        #expect(playback.deadline - playback.startedAt == ms(740) + .seconds(8) + .seconds(1))
        await h.advance(.seconds(10))
        let alert = try await h.remote.haptics.play(XRCHapticPattern(effects: [.effect(.alert750ms)]))
        #expect(alert.deadline - alert.startedAt == ms(750) + .seconds(1))
    }

    @Test("A remote that doesn't report ends: the end is estimated at the expected end, or at the time limit")
    func estimatedEnd() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        a.notificationErrors[GATT.playHaptic] = .communicationFailed("ATT error 3")
        let h = Harness(world: world)
        try await h.select(a)
        #expect(h.remote.connectionState == .connected)
        #expect(!h.remote.haptics.capabilities.reportsPlaybackEnd)
        try await h.remote.vibrate(.long)
        await h.advance(ms(619))
        #expect(h.remote.isVibrating)
        await h.advance(ms(1))
        #expect(h.remote.haptics.lastPlayback?.end == .estimated)
        // Unknown length: until the time limit.
        try await h.remote.haptics.play(.confirmation)
        await h.advance(.seconds(2) + ms(999))
        #expect(h.remote.isVibrating)
        await h.advance(ms(1))
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.lastPlayback?.end == .estimated)
    }

    @Test("A playback's times are the iPhone's: from the write's answer to the end report, not the motor's")
    func playbackTimesOnTheIPhone() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy212)
        a.playbackEnd = .afterDuration
        let h = Harness(world: world)
        try await h.select(a)
        // The remote starts as it receives the write; its answer reaches the iPhone 31 ms later, the end
        // report at once.
        a.faults.writeResponseDelay = ms(31)
        let vibration = try XRCVibration(strength: .strong, duration: ms(640))
        let playback = try await h.run { try await h.remote.haptics.play(XRCHapticPattern(vibration)) }
        #expect(playback.expectedDuration == .nominal(ms(660)))
        let finished = try #require(try await h.run { try await h.remote.haptics.waitUntilFinished() })
        #expect(finished.end == .reported)
        let onRemote = try #require(a.playbacks.last)
        #expect(try #require(onRemote.endedAt) - onRemote.startedAt == ms(660))
        #expect(try #require(finished.endedAt) - finished.startedAt == ms(629))
    }

    // MARK: Concurrency

    @Test("One playback at a time: anything else is refused, nothing is queued")
    func busy() async throws {
        let (h, a) = try await connected(.legacy212)
        try await h.remote.haptics.play(.success)
        await #expect(throws: XRCError.busy) { try await h.remote.vibrate() }
        await #expect(throws: XRCError.busy) { try await h.remote.haptics.play(.confirmation) }
        await #expect(throws: XRCError.busy) { try await h.run { try await h.remote.identify() } }
        #expect(a.hapticCommands.count == 2)
        a.finishVibration()
        await h.settle()
        // Nothing refused is played later.
        await h.advance(.seconds(10))
        #expect(a.hapticCommands.count == 2)
        try await h.remote.vibrate()
        #expect(a.hapticCommands.count == 3)
    }

    @Test("Two calls at the same moment: the second is refused before anything is written")
    func simultaneousCalls() async throws {
        let (h, a) = try await connected()
        let first = play(.heartbeat, on: h.remote)
        let second = play(.vibration(.short), on: h.remote)
        let third = play(.confirmation, on: h.remote)
        let results = [await first.value, await second.value, await third.value]
        #expect(results.filter { $0 == nil }.count == 1)
        #expect(results.filter { $0 == .busy }.count == 2)
        // One command: the heartbeat's sequence and Play, or the vibration, never both.
        #expect(a.hapticCommands.filter { $0 != .play }.count == 1)
    }

    @Test("A protocol 2.2 remote that is still vibrating answers busy; XRCKit records no playback")
    func remoteBusy() async throws {
        let (h, a) = try await connected()
        try await h.remote.vibrate()
        a.rejectsHapticsWhileVibrating = true
        // XRCKit gave up waiting, the remote still vibrates.
        await h.advance(.seconds(2))
        #expect(!h.remote.isVibrating)
        await #expect(throws: XRCError.busy) { try await h.remote.haptics.play(.confirmation) }
        #expect(!h.remote.isVibrating)
        #expect(!h.remote.haptics.isBusy)
    }

    @Test("A screen text waits for the end of a pattern, then is written")
    func screenDuringPlayback() async throws {
        let (h, a) = try await connected(.legacy212)
        try await h.remote.haptics.play(.countdown)
        let text = Task { @MainActor () -> XRCError? in
            do throws(XRCError) { try await h.remote.showText(XRCScreenText("Q♥")); return nil } catch { return error }
        }
        await h.advance(ms(1500))
        #expect(!h.central.writes.contains { $0.attribute == GATT.screenText })
        a.finishVibration()
        await h.settle()
        #expect(await text.value == nil)
        #expect(h.central.writes.last?.attribute == GATT.screenText)
    }

    @Test("identify() is a playback: three pulses, three end reports")
    func identify() async throws {
        let (h, a) = try await connected(.legacy212)
        try await h.run { try await h.remote.identify() }
        #expect(h.remote.isVibrating)
        let playback = try #require(h.remote.haptics.current)
        #expect(playback.pattern == nil)
        #expect(playback.version == .vibrationSteps)
        a.finishVibration()
        a.finishVibration()
        await h.settle()
        #expect(h.remote.isVibrating)
        a.finishVibration()
        await h.settle()
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.lastPlayback?.end == .reported)
        #expect(a.hapticCommands.count == 3)
        await #expect(throws: XRCError.busy) {
            try await h.remote.haptics.play(.confirmation)
            try await h.run { try await h.remote.identify() }
        }
    }

    // MARK: Cancellation and disconnection

    @Test("A cancelled task sends nothing, or nothing more")
    func cancellation() async throws {
        let (h, a) = try await connected()
        let remote = h.remote
        let cancelled = Task { @MainActor () -> XRCError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do throws(XRCError) { try await remote.haptics.play(.heartbeat); return nil } catch { return error }
        }
        #expect(await cancelled.value == .cancelled)
        #expect(a.hapticCommands.isEmpty)
        // Cancelled between the sequence and Play: the sequence is written, nothing plays.
        let task = play(.heartbeat, on: remote)
        a.afterWrite = { attribute in if attribute == GATT.hapticSequence { task.cancel() } }
        #expect(await task.value == .cancelled)
        #expect(a.hapticCommands.count == 1)
        #expect(a.playedSequences.isEmpty)
        #expect(!remote.isVibrating)
        #expect(!remote.haptics.isBusy)
    }

    @Test("Cancelling a wait doesn't stop the playback")
    func waitCancellation() async throws {
        let (h, _) = try await connected()
        try await h.remote.vibrate()
        let waiter = Task { @MainActor () -> XRCError? in
            do throws(XRCError) { _ = try await h.remote.haptics.waitUntilFinished(); return nil } catch { return error }
        }
        await h.settle()
        waiter.cancel()
        #expect(await waiter.value == .cancelled)
        #expect(h.remote.isVibrating)
    }

    @Test("A disconnection ends the playback on XRCKit's side; nothing is replayed after reconnection")
    func disconnection() async throws {
        let (h, a) = try await connected(.legacy212)
        try await h.remote.haptics.play(.heartbeat)
        let waiter = Task { @MainActor in try await h.remote.haptics.waitUntilFinished() }
        a.leaveRange()
        await h.settle()
        #expect(try await waiter.value?.end == .connectionEnded)
        #expect(!h.remote.isVibrating)
        a.returnToRange()
        await h.settle()
        for _ in 0..<20 where h.remote.connectionState != .connected { await h.settle() }
        #expect(h.remote.connectionState == .connected)
        await h.advance(.seconds(20))
        #expect(a.hapticCommands.count == 2)
        try await h.remote.vibrate()
        #expect(a.hapticCommands.count == 3)
    }

    // MARK: Maintenance

    @Test("A maintenance session makes haptics busy; its haptic writes are checked")
    func maintenance() async throws {
        let (h, a) = try await connected()
        let session = try await h.remote.beginMaintenanceSession()
        await #expect(throws: XRCError.busy) { try await h.remote.haptics.play(.confirmation) }
        await #expect(throws: XRCError.busy) { try await h.remote.vibrate() }
        // Play before a checked sequence of this session: refused, the remote's kept sequence is never replayed.
        await #expect(throws: XRCError.self) { try await session.write(Data([0x01]), to: GATT.playHaptic) }
        await #expect(throws: XRCError.invalidArgument("effect 118 plays until it is stopped and the remote can't stop it")) {
            try await session.write(Data([1, 118, 0, 0, 0, 0, 0, 0]), to: GATT.hapticSequence)
        }
        await #expect(throws: XRCError.self) { try await session.write(Data([1, 2]), to: GATT.hapticSequence) }
        await #expect(throws: XRCError.unsupported(.vibrationPauses)) {
            try await session.write(Data([0x89, 0x05, 0x89]), to: GATT.freeHaptic)
        }
        await #expect(throws: XRCError.self) { try await session.write(Data(repeating: 0x89, count: 51), to: GATT.freeHaptic) }
        #expect(a.hapticCommands.isEmpty)
        try await session.write(Data([1, 0x8C, 2, 0, 0, 0, 0, 0]), to: GATT.hapticSequence)
        try await session.write(Data([0x01]), to: GATT.playHaptic)
        #expect(a.playedSequences == [Data([1, 0x8C, 2, 0, 0, 0, 0, 0])])
        session.end()
        a.finishVibration()
        await h.settle()
        try await h.remote.vibrate()
        a.finishVibration()
        await h.settle()
        #expect(h.remote.haptics.lastPlayback?.end == .reported)
        // A vibration started by a maintenance session reports its end after the session: that report
        // doesn't end the app's next playback.
        let second = try await h.remote.beginMaintenanceSession()
        try await second.write(Data([0x89]), to: GATT.freeHaptic)
        second.end()
        try await h.remote.vibrate(.short)
        a.finishVibration()
        await h.settle()
        #expect(h.remote.isVibrating)
        await h.advance(ms(100))
        a.finishVibration()
        await h.settle()
        #expect(!h.remote.isVibrating)
        #expect(h.remote.haptics.lastPlayback?.end == .reported)
    }
}
