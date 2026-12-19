#if os(iOS)
import Foundation
import Testing
@testable import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The Haptics tab's Loop (`HapticLoop`), through the dashboard's single haptics path: one play at a time,
/// the next one `interval` after XRCKit ends the previous playback, and nothing more after a stop, whatever
/// stops it. On XRCKit's real engine with a virtual remote (firmware 2.1.2: a 20 ms end pulse after
/// vibration steps, end reports) and the simulator's manual clock, which also times the loop's rests.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HapticLoopTests {
    @MainActor struct Rig {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let model: XRCDashboardModel

        var loop: HapticLoop { model.hapticLoop }
        var plays: [XRCVirtualHapticPlayback] { virtual.playbacks }

        /// Moves time forward in 10 ms steps, letting the work started run after each: a play's Bluetooth
        /// exchanges take no time but several turns of the main actor.
        func advance(_ duration: Duration) async {
            var left = duration
            while left > .zero {
                let step = min(left, .milliseconds(10))
                await simulator.advance(by: step)
                left -= step
            }
        }

        /// Moves time forward in one go, to check that nothing more happens: cheaper than ``advance(_:)``.
        func skip(_ duration: Duration) async { await simulator.advance(by: duration) }

        /// Lets a play started by the test (a tap) reach the remote: it takes a few Bluetooth exchanges and
        /// no time, which `advance` would otherwise jump over.
        func untilAccepted() async {
            for _ in 0..<200 {
                if !loop.isRunning || model.remote.haptics.isPlaying || loop.phase != .playing { return }
                await simulator.settle()
            }
        }

        /// Rests between the end of each play and the start of the next, in milliseconds.
        var rests: [Int] {
            zip(plays, plays.dropFirst()).compactMap { previous, next in
                previous.endedAt.map { (next.startedAt - $0).milliseconds }
            }
        }

        /// No play started before the previous one ended.
        var playsNeverOverlap: Bool {
            zip(plays, plays.dropFirst()).allSatisfy { previous, next in
                previous.endedAt.map { $0 <= next.startedAt } ?? false
            }
        }

        func logged(_ title: String) -> [LogEntry] { model.log.entries.filter { $0.title == title } }
    }

    /// A connected virtual remote, the Haptics tab in use, Loop on with a 2 s interval, 200 ms vibrations.
    private func rig(loop isEnabled: Bool = true) async throws -> Rig {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 2000))
        model.hapticLoop.clock = try #require(simulator.virtualClock)
        model.activity.selectedTab = .haptics
        model.vibrationDuration = 200
        model.hapticLoop.isEnabled = isEnabled
        await simulator.settle()
        return Rig(simulator: simulator, virtual: virtual, model: model)
    }

    // MARK: Plays and timing

    @Test func loopOffPlaysOnce() async throws {
        let rig = try await rig(loop: false)
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
        #expect(!rig.loop.isRunning)
        #expect(rig.logged("Loop started").isEmpty)
    }

    @Test func repeatsTheIntervalAfterEachEnd() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.simulator.settle()
        #expect(rig.loop.isRunning)
        #expect(rig.loop.phase == .playing)
        #expect(rig.loop.subject == "Vibration · Medium, 200 ms")

        // 200 ms + the 20 ms end pulse, then a 2 s rest: about one play every 2.22 s.
        await rig.advance(.milliseconds(7000))
        #expect(rig.plays.count == 4)
        #expect(rig.loop.count == rig.plays.count)
        #expect(rig.playsNeverOverlap)
        for rest in rig.rests { #expect(abs(rest - 2000) <= 12, "rest of \(rest) ms") }
        for play in rig.plays.dropLast() {
            #expect(play.endedAt.map { ($0 - play.startedAt).milliseconds } == 220)
        }
        #expect(rig.model.hapticError == nil)
        #expect(rig.virtual.refusals.isEmpty)
        let accepted = rig.logged("Vibration accepted")
        #expect(accepted.count == 4)
        #expect(accepted.last?.details.contains("Loop, play 4") == true)
    }

    @Test func aReadyMadePatternRepeatsAfterItsReportedEnd() async throws {
        let rig = try await rig()
        rig.loop.interval = .seconds(1)
        await rig.model.play(.doublePulse)
        await rig.untilAccepted()
        await rig.advance(.seconds(5))
        #expect(rig.plays.count >= 3)
        #expect(rig.playsNeverOverlap)
        for rest in rig.rests { #expect(abs(rest - 1000) <= 12, "rest of \(rest) ms") }
        #expect(rig.loop.subject == "Double Pulse")
        #expect(rig.virtual.refusals.isEmpty)
    }

    @Test func effectsRepeatToo() async throws {
        let rig = try await rig()
        rig.loop.interval = .milliseconds(500)
        await rig.model.play(try #require(XRCHapticEffect.all.first))
        await rig.untilAccepted()
        await rig.advance(.seconds(3))
        #expect(rig.plays.count >= 3)
        #expect(rig.playsNeverOverlap)
        #expect(rig.loop.subject?.hasPrefix("Effect · ") == true)
    }

    // MARK: Stop

    @Test func stopDuringAPlayLetsItFinishAndPlaysNoMore() async throws {
        let rig = try await rig()
        rig.model.vibrationDuration = 1000
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(300))
        #expect(rig.loop.phase == .playing)
        #expect(rig.virtual.isVibrating)

        rig.loop.stop(reason: "Stop tapped")
        #expect(!rig.loop.isRunning)
        // The vibration already accepted can't be interrupted: the UI says it finishes.
        #expect(rig.loop.isFinishingLastPlay(rig.model.remote.haptics.current))
        #expect(rig.loop.lastStop == HapticLoop.Stop(subject: "Vibration · Medium, 1000 ms", reason: "Stop tapped", plays: 1))

        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
        #expect(!rig.loop.isFinishingLastPlay(rig.model.remote.haptics.current))
        #expect(rig.logged("Loop stopped").count == 1)
    }

    @Test func stopDuringTheRestCancelsTheNextPlay() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        guard case .resting = rig.loop.phase else {
            Issue.record("expected a rest, got \(rig.loop.phase)")
            return
        }
        rig.loop.stop(reason: "Stop tapped")
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
        #expect(rig.loop.lastStop?.plays == 1)
    }

    @Test func turningLoopOffStopsIt() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(500))
        rig.loop.isEnabled = false
        #expect(rig.loop.lastStop?.reason == "Loop turned off")
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
    }

    // MARK: Interval

    @Test func aShorterIntervalAppliesToTheRestInProgress() async throws {
        let rig = try await rig()
        rig.loop.interval = .seconds(10)
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))   // ended at 220 ms, resting
        rig.loop.interval = .seconds(1)
        await rig.advance(.milliseconds(500))
        #expect(rig.plays.count == 2)
        #expect(rig.rests.first.map { abs($0 - 1000) <= 12 } == true)

        // Lowered below the time already rested: the next play starts at once.
        rig.loop.interval = .seconds(10)
        await rig.advance(.seconds(3))
        #expect(rig.plays.count == 2)
        rig.loop.interval = .milliseconds(500)
        await rig.simulator.settle()
        #expect(rig.plays.count == 3)
        #expect(rig.playsNeverOverlap)
    }

    @Test func aLongerIntervalDelaysTheRestInProgress() async throws {
        let rig = try await rig()
        rig.loop.interval = .seconds(1)
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(500))
        rig.loop.interval = .seconds(5)
        await rig.advance(.seconds(3))
        #expect(rig.plays.count == 1)
        await rig.advance(.seconds(2))
        #expect(rig.plays.count == 2)
        #expect(rig.rests.first.map { abs($0 - 5000) <= 12 } == true)
    }

    // MARK: Another play

    @Test func anotherPlayDuringAPlayStartsAtItsEnd() async throws {
        let rig = try await rig()
        rig.model.vibrationDuration = 1000
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(300))
        await rig.model.play(.doublePulse)
        await rig.untilAccepted()
        // The old loop stopped; the new one waits instead of being refused as busy.
        #expect(rig.loop.phase == .waitingForCurrentEnd)
        #expect(rig.loop.subject == "Double Pulse")
        #expect(rig.logged("Loop stopped").first?.details.contains("Another play requested") == true)

        await rig.advance(.milliseconds(800))   // the vibration ended at 1020 ms
        #expect(rig.plays.count == 2)
        #expect(rig.rests.first.map { (0...12).contains($0) } == true, "starts at the end of the previous play")
        #expect(rig.model.hapticError == nil)
        #expect(rig.virtual.refusals.isEmpty)

        await rig.advance(.seconds(5))
        #expect(rig.playsNeverOverlap)
        #expect(rig.plays.dropFirst().allSatisfy { $0.content == rig.plays[1].content })
        #expect(rig.logged("Loop started").count == 2)
    }

    @Test func anotherPlayDuringTheRestStartsAtOnce() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        await rig.model.play(.doublePulse)
        await rig.untilAccepted()
        await rig.simulator.settle()
        #expect(rig.plays.count == 2)
        #expect(rig.loop.count == 1)
        #expect(rig.loop.subject == "Double Pulse")
    }

    @Test func twoQuickPlaysMakeOneLoop() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.model.vibrate()
        await rig.model.play(.doublePulse)
        await rig.untilAccepted()
        await rig.advance(.seconds(5))
        #expect(rig.playsNeverOverlap)
        #expect(rig.virtual.refusals.isEmpty)
        #expect(rig.model.hapticError == nil)
        #expect(rig.loop.subject == "Double Pulse")
        #expect(rig.loop.count == rig.plays.count)
        #expect(rig.logged("Loop stopped").count == 2)
    }

    // MARK: Interruptions

    @Test func aDisconnectionStopsTheLoopForGood() async throws {
        let rig = try await rig()
        rig.model.vibrationDuration = 1000
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(300))
        rig.virtual.leaveRange()
        await rig.advance(.seconds(5))
        #expect(!rig.loop.isRunning)
        let plays = rig.plays.count

        rig.virtual.returnToRange()
        await rig.skip(.seconds(20))
        #expect(rig.model.remote.connectionState == .connected)
        #expect(!rig.loop.isRunning)
        #expect(rig.plays.count == plays)
    }

    @Test func aDisconnectionDuringTheRestStopsTheLoop() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        rig.virtual.powerOff()
        await rig.advance(.seconds(5))
        #expect(!rig.loop.isRunning)
        rig.virtual.powerOn()
        await rig.skip(.seconds(20))
        #expect(rig.plays.count == 1)
        #expect(!rig.loop.isRunning)
    }

    @Test func leavingTheTabOrTheAppStopsTheLoop() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        rig.model.activity.selectedTab = .screen
        #expect(!rig.loop.isRunning)
        rig.model.activity.selectedTab = .haptics
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
        #expect(rig.loop.isEnabled, "the switch stays as the user left it")

        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        #expect(rig.loop.isRunning)
        rig.model.sceneChanged(to: .background)
        #expect(!rig.loop.isRunning)
        rig.model.sceneChanged(to: .active)
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 2)

        await rig.model.vibrate()
        await rig.untilAccepted()
        rig.model.isCovered = true
        #expect(!rig.loop.isRunning)
    }

    @Test func playsOutsideTheHapticsTabNeverLoop() async throws {
        let rig = try await rig()
        rig.model.activity.selectedTab = .remote
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
        #expect(!rig.loop.isRunning)
    }

    @Test func aFailedPlayStopsTheLoop() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        rig.virtual.faults.refusesCommands = .communicationFailed("refused by the test")
        await rig.skip(.seconds(10))
        #expect(!rig.loop.isRunning)
        #expect(rig.virtual.refusals.count == 1, "one refused attempt, never retried")
        #expect(rig.model.hapticError != nil)
        #expect(rig.loop.lastStop?.plays == 1)
    }

    @Test func aBusyRemoteRefusesTheFirstPlayAndNoLoopRuns() async throws {
        let rig = try await rig(loop: false)
        rig.model.vibrationDuration = 1000
        await rig.model.vibrate()
        await rig.untilAccepted()
        rig.loop.isEnabled = true
        await rig.model.play(.doublePulse)
        await rig.untilAccepted()
        await rig.simulator.settle()
        // A single play in progress (not a loop's): XRCKit refuses, nothing waits, nothing repeats.
        #expect(!rig.loop.isRunning)
        #expect(rig.model.hapticError != nil)
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
    }

    @Test func anEndNotReportedInTimeStopsTheLoop() async throws {
        let rig = try await rig()
        rig.virtual.faults.hidesPlaybackEnd = true
        await rig.model.vibrate()
        await rig.untilAccepted()
        // XRCKit waits for the report until the expected length plus its margin.
        await rig.advance(.seconds(5))
        #expect(!rig.loop.isRunning)
        #expect(rig.loop.lastStop?.reason.contains("not reported") == true)
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
    }

    @Test func anExclusiveOperationStopsTheLoopAndRefusesANewOne() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        rig.model.exclusiveOperation = "Updating the firmware."
        #expect(!rig.loop.isRunning)
        await rig.model.vibrate()
        await rig.untilAccepted()
        #expect(!rig.loop.isRunning)
        rig.model.exclusiveOperation = nil
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
    }

    @Test func closingStopsTheLoop() async throws {
        let rig = try await rig()
        await rig.model.vibrate()
        await rig.untilAccepted()
        await rig.advance(.milliseconds(1000))
        rig.model.close()
        #expect(!rig.loop.isRunning)
        await rig.skip(.seconds(10))
        #expect(rig.plays.count == 1)
    }

    @Test func aNewDashboardStartsWithLoopOff() async throws {
        let rig = try await rig()
        #expect(rig.loop.isEnabled)
        let next = XRCDashboardModel(remote: rig.model.remote, isVirtual: true)
        #expect(!next.hapticLoop.isEnabled)
        #expect(!next.hapticLoop.isRunning)
        #expect(next.hapticLoop.interval == HapticLoop.defaultInterval)
    }
}
#endif
