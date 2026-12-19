#if os(iOS)
import Foundation
import PencilKit
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// Haptics Loop, Screen Drawing and Auto Send together, on XRCKit's real engine with a virtual remote
/// (firmware 2.1.2: the screen draws nothing while it vibrates) and the simulator's manual clock: what one
/// feature leaves behind never makes the other send, repeat or fail, and nothing starts again by itself.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FeatureIntegrationTests {
    @MainActor struct Rig {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let model: XRCDashboardModel

        func advance(_ duration: Duration) async { await simulator.advance(by: duration) }

        /// Moves to `tab`, with the drawing shown when it is the Screen tab.
        func show(_ tab: DashboardTab) async {
            model.screenDrawing.isShown = tab == .screen
            model.activity.selectedTab = tab
            await simulator.settle()
        }

        /// Replaces the drawing with `n` horizontal strokes and waits for its image.
        func draw(_ n: Int) async {
            model.screenDrawing.drawingChanged(FeatureIntegrationTests.drawing(strokes: n))
            await model.screenDrawing.waitForConversion()
            await simulator.settle()
        }

        /// The complete images the remote received, in order.
        var receivedImages: [Data] { virtual.screen.completedImages }

        /// No playback started before the previous one ended.
        var playsNeverOverlap: Bool {
            let plays = virtual.playbacks
            return zip(plays, plays.dropFirst()).allSatisfy { previous, next in
                previous.endedAt.map { $0 <= next.startedAt } ?? false
            }
        }

        var failures: [String] { model.log.entries.filter { $0.category == .failure }.map(\.title) }

        /// The latest log entries, for failure messages.
        var recentLog: Comment {
            Comment(rawValue: model.log.entries.suffix(12).map { "\($0.title) \($0.details)" }.joined(separator: " | "))
        }
    }

    /// A connected virtual remote; Loop's rests on the simulator's clock; 200 ms vibrations.
    private func rig(_ tab: DashboardTab = .haptics) async throws -> Rig {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 2000))
        model.hapticLoop.clock = try #require(simulator.virtualClock)
        model.vibrationDuration = 200
        let rig = Rig(simulator: simulator, virtual: virtual, model: model)
        await rig.show(tab)
        virtual.clearHistory()
        return rig
    }

    /// A synthetic drawing: `count` horizontal strokes across the canvas, 12 points apart.
    static func drawing(strokes count: Int) -> PKDrawing {
        let ink = PKInk(.pen, color: .black)
        let width = ScreenDrawingCanvas.size.width
        let strokes = (0..<count).map { index in
            let y = CGFloat(8 + (index * 12) % Int(ScreenDrawingCanvas.size.height - 16))
            let points = stride(from: CGFloat(16), through: width - 16, by: 32).enumerated().map { step, x in
                PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: TimeInterval(step) / 60,
                              size: CGSize(width: 8, height: 8), opacity: 1, force: 1, azimuth: 0,
                              altitude: .pi / 2)
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: .distantPast))
        }
        return PKDrawing(strokes: strokes)
    }

    // MARK: A vibration and the screen

    /// Firmware 2.1.x draws nothing while it vibrates, and XRCKit writes nothing to the screen meanwhile: the
    /// loop's last vibration, still playing after the user left Haptics, holds Auto Send back, which then
    /// shows the last drawing only, and the loop never plays again.
    @Test func aLoopVibrationStillPlayingDelaysAutoSendWhichThenShowsOnlyTheLastDrawing() async throws {
        let rig = try await rig()
        rig.virtual.playbackEnd = .manually
        rig.model.hapticLoop.isEnabled = true
        await rig.model.vibrate()
        await rig.simulator.settle()
        #expect(rig.model.hapticLoop.isRunning)
        #expect(rig.virtual.playbacks.count == 1)

        await rig.show(.screen)
        #expect(!rig.model.hapticLoop.isRunning)
        #expect(rig.model.remote.haptics.isPlaying)
        await rig.draw(1)
        rig.model.autoSend.isOn = true
        for strokes in 2...6 { await rig.draw(strokes) }
        #expect(rig.model.autoSend.isOn, rig.recentLog)
        #expect(rig.virtual.screen.imageWrites.isEmpty)
        #expect(rig.model.autoSend.state == .sending || rig.model.autoSend.state == .waiting)

        rig.virtual.finishPlayback()
        await rig.advance(.seconds(3))
        let last = rig.model.screenDrawing.image
        #expect(rig.virtual.screen.content == .image(last))
        #expect(rig.receivedImages == [last.bitmap])
        #expect(rig.model.autoSend.state == .idle)
        #expect(rig.virtual.playbacks.count == 1)
        #expect(rig.failures.isEmpty)
    }

    /// Leaving the Screen tab while an image is being written: that image finishes, the one waiting behind it
    /// is dropped, and a loop started on Haptics meanwhile plays without overlap, refusal or failure.
    @Test func anImageBeingWrittenFinishesWhileALoopStartsOnHaptics() async throws {
        let rig = try await rig(.screen)
        rig.virtual.faults.writeResponseDelay = .milliseconds(20)
        rig.model.autoSend.isOn = true
        await rig.draw(1)
        let first = rig.model.screenDrawing.image
        await rig.advance(.milliseconds(30))
        #expect(rig.model.remote.screen.transfer?.image == first, rig.recentLog)
        await rig.draw(2)
        let second = rig.model.screenDrawing.image
        #expect(first != second)

        await rig.show(.haptics)
        #expect(!rig.model.autoSend.isOn)
        rig.model.hapticLoop.interval = .milliseconds(500)
        rig.model.hapticLoop.isEnabled = true
        await rig.model.vibrate()
        await rig.advance(.seconds(4))

        #expect(rig.virtual.screen.content == .image(first))
        #expect(rig.receivedImages == [first.bitmap])
        #expect(rig.virtual.playbacks.count >= 3)
        #expect(rig.playsNeverOverlap)
        #expect(rig.model.hapticError == nil)
        #expect(rig.failures.isEmpty, rig.recentLog)
        rig.model.hapticLoop.stop(reason: "Test ended")
    }

    /// A playback whose end is reported late (within XRCKit's deadline): the loop waits for it, automatic images
    /// wait for it too, and once it is reported both go on in order, without overlap.
    @Test func aLateEndReportHoldsBothTheLoopAndTheScreen() async throws {
        let rig = try await rig()
        rig.virtual.playbackEnd = .manually
        rig.model.hapticLoop.interval = .milliseconds(200)
        rig.model.hapticLoop.isEnabled = true
        await rig.model.vibrate()
        // 900 ms after the start, past the expected 220 ms but before XRCKit's deadline.
        await rig.advance(.milliseconds(900))
        #expect(rig.virtual.playbacks.count == 1)
        #expect(rig.model.hapticLoop.isRunning)
        #expect(rig.model.remote.haptics.isPlaying)
        rig.virtual.finishPlayback()
        await rig.advance(.milliseconds(300))
        #expect(rig.virtual.playbacks.count == 2)
        #expect(rig.model.hapticLoop.count == 2)

        // Never reported: the loop stops instead of playing over a vibration that may go on.
        await rig.advance(.seconds(3))
        #expect(!rig.model.hapticLoop.isRunning)
        #expect(rig.model.hapticLoop.lastStop?.reason.contains("not reported") == true)
        // A very late report starts nothing.
        rig.virtual.finishPlayback()
        await rig.advance(.seconds(5))
        #expect(rig.virtual.playbacks.count == 2)
        #expect(rig.playsNeverOverlap)
    }

    // MARK: The exclusive operation

    /// An operation that needs the remote stops the loop during its rest and refuses the drawing in both
    /// modes; when it ends, nothing comes back by itself on either tab.
    @Test func anExclusiveOperationStopsAndRefusesEachFeatureAndNothingResumes() async throws {
        let rig = try await rig()
        rig.model.hapticLoop.interval = .seconds(3)
        rig.model.hapticLoop.isEnabled = true
        await rig.model.vibrate()
        await rig.advance(.milliseconds(500))
        guard case .resting = rig.model.hapticLoop.phase else {
            Issue.record("The loop should be resting, not \(rig.model.hapticLoop.phase)")
            return
        }
        rig.model.exclusiveOperation = "An operation needs the remote."
        #expect(!rig.model.hapticLoop.isRunning)
        await rig.model.vibrate()
        #expect(!rig.model.hapticLoop.isRunning)

        await rig.show(.screen)
        await rig.draw(3)
        rig.model.autoSend.isOn = true
        #expect(!rig.model.autoSend.isOn)
        await rig.model.sendDrawing()
        await rig.advance(.seconds(5))
        #expect(rig.virtual.playbacks.count == 1)
        #expect(rig.virtual.screen.imageWrites.isEmpty)
        let failures = rig.failures
        #expect(failures.contains("Vibration refused"))
        #expect(failures.contains("Drawing refused"))

        rig.model.exclusiveOperation = nil
        await rig.draw(4)
        await rig.advance(.seconds(5))
        await rig.show(.haptics)
        await rig.advance(.seconds(5))
        #expect(rig.virtual.playbacks.count == 1)
        #expect(rig.virtual.screen.imageWrites.isEmpty)
        #expect(!rig.model.hapticLoop.isRunning && !rig.model.autoSend.isOn)
    }

    // MARK: Disconnections and reconnections

    /// A disconnection while the loop rests, then a reconnection before the rest would have ended: the loop
    /// never plays again, on any tab.
    @Test func aReconnectionDuringTheLoopsRestPlaysNothing() async throws {
        let rig = try await rig()
        rig.model.hapticLoop.interval = .seconds(10)
        rig.model.hapticLoop.isEnabled = true
        await rig.model.vibrate()
        await rig.advance(.milliseconds(500))
        #expect(rig.virtual.playbacks.count == 1)
        rig.virtual.leaveRange()
        await rig.advance(.seconds(1))
        #expect(rig.model.remote.connectionState != .connected)
        #expect(!rig.model.hapticLoop.isRunning)
        rig.virtual.returnToRange()
        try await rig.simulator.run { try await rig.model.remote.waitUntilConnected(timeout: .seconds(30)) }
        await rig.advance(.seconds(15))
        #expect(rig.virtual.playbacks.count == 1)
        #expect(!rig.model.hapticLoop.isRunning)
    }

    /// A disconnection while an automatic image is being written and another waits, then a reconnection: no image
    /// is written again, Auto Send stays off, and later drawings send nothing.
    @Test func aReconnectionAfterAnAutomaticTransferSendsNothing() async throws {
        let rig = try await rig(.screen)
        rig.virtual.faults.writeResponseDelay = .milliseconds(20)
        rig.model.autoSend.isOn = true
        await rig.draw(1)
        await rig.advance(.milliseconds(30))
        await rig.draw(2)
        #expect(rig.model.autoSend.state == .waiting, "\(rig.model.autoSend.state) \(rig.recentLog.rawValue)")
        rig.virtual.leaveRange()
        await rig.simulator.settle()
        #expect(!rig.model.autoSend.isOn)
        let writes = rig.virtual.screen.imageWrites.count

        rig.virtual.faults.writeResponseDelay = .zero
        rig.virtual.returnToRange()
        try await rig.simulator.run { try await rig.model.remote.waitUntilConnected(timeout: .seconds(30)) }
        await rig.advance(.seconds(2))
        await rig.draw(3)
        await rig.advance(.seconds(2))
        #expect(rig.virtual.screen.imageWrites.count == writes)
        #expect(rig.receivedImages.isEmpty)
        #expect(!rig.model.autoSend.isOn)
    }

    /// The background and back, with Auto Send on, then with a loop running: nothing is sent on return.
    @Test func comingBackFromTheBackgroundSendsAndPlaysNothing() async throws {
        let rig = try await rig(.screen)
        rig.model.autoSend.isOn = true
        await rig.draw(1)
        await rig.advance(.seconds(1))
        let images = rig.receivedImages.count
        #expect(images == 1)
        rig.model.sceneChanged(to: .background)
        rig.model.sceneChanged(to: .active)
        await rig.draw(2)
        await rig.advance(.seconds(2))
        #expect(!rig.model.autoSend.isOn)
        #expect(rig.receivedImages.count == images)

        await rig.show(.haptics)
        rig.model.hapticLoop.interval = .seconds(1)
        rig.model.hapticLoop.isEnabled = true
        await rig.model.vibrate()
        await rig.advance(.milliseconds(500))
        let plays = rig.virtual.playbacks.count
        rig.model.sceneChanged(to: .inactive)
        rig.model.sceneChanged(to: .background)
        rig.model.sceneChanged(to: .active)
        await rig.advance(.seconds(5))
        #expect(!rig.model.hapticLoop.isRunning)
        #expect(rig.virtual.playbacks.count == plays)
        // Loop stays on: the next play the user asks for loops again.
        #expect(rig.model.hapticLoop.isEnabled)
    }

    // MARK: Many changes

    /// Many drawing changes while a vibration holds the screen: the conversions and the requests never pile
    /// up, and once the screen is free the remote receives the last drawing only.
    @Test func manyDrawingChangesNeverQueueUp() async throws {
        let rig = try await rig()
        rig.virtual.playbackEnd = .manually
        await rig.model.vibrate()
        await rig.simulator.settle()
        await rig.show(.screen)
        rig.model.autoSend.isOn = true
        await rig.draw(1)
        // Changes faster than the conversion: most are skipped.
        for strokes in 2...60 {
            rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: strokes))
            await rig.simulator.settle()
            #expect(rig.model.remote.screen.transfer == nil)
            #expect(rig.model.autoSend.state != .idle)
        }
        await rig.model.screenDrawing.waitForConversion()
        await rig.simulator.settle()
        #expect(rig.virtual.screen.imageWrites.isEmpty)

        rig.virtual.finishPlayback()
        await rig.advance(.seconds(3))
        let last = rig.model.screenDrawing.image
        #expect(rig.receivedImages == [last.bitmap])
        #expect(rig.virtual.screen.content == .image(last))
        #expect(rig.model.autoSend.state == .idle)
        #expect(rig.failures.isEmpty, rig.recentLog)
    }

    /// Clear Drawing erases the drawing only, even with Auto Send on: the remote's screen keeps what it shows
    /// until Send Drawing sends the blank drawing, or Auto Send the next stroke.
    @Test func clearDrawingLeavesTheRemotesScreenAlone() async throws {
        let rig = try await rig(.screen)
        await rig.draw(2)
        try await rig.simulator.run { await rig.model.sendDrawing() }
        let shown = rig.virtual.screen.content
        #expect(shown == .image(rig.model.screenDrawing.image))
        rig.model.autoSend.isOn = true
        rig.model.screenDrawing.clear()
        await rig.model.screenDrawing.waitForConversion()
        await rig.advance(.seconds(1))
        #expect(rig.model.screenDrawing.isEmpty)
        #expect(rig.model.screenDrawing.image == .blank)
        #expect(rig.virtual.screen.content == shown)
        #expect(rig.receivedImages.count == 1)
    }
}
// MARK: Motion with the other features

extension FeatureIntegrationTests {
    /// A real remote's gyroscope reads several degrees per second at rest.
    private static let gyroscopeOffset = XRCMotionVector(x: 1.5, y: -2.0, z: 8.8)

    /// The remote at rest, read by a gyroscope with ``gyroscopeOffset``.
    private static var restWithOffset: XRCMotionScenario {
        let rest = XRCMotionScenario.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 3)
        let offset = gyroscopeOffset
        return XRCMotionScenario(duration: rest.duration) { time in
            var reading = rest.reading(at: time)
            let rate = reading.rotationRate
            reading.rotationRate = XRCMotionVector(x: rate.x + offset.x, y: rate.y + offset.y, z: rate.z + offset.z)
            return reading
        }
    }

    /// The Motion tab's statuses, in 25 ms steps, for `duration`: whether Calibrating… showed.
    private func calibrates(_ rig: Rig, within duration: Duration) async -> Bool {
        var calibrating = false
        var left = duration
        while left > .zero {
            await rig.simulator.advance(by: .milliseconds(25))
            if case .calibrating = rig.model.motion.display.status { calibrating = true }
            left -= .milliseconds(25)
        }
        return calibrating
    }

    /// On the dashboard: the accelerometer's switch alone keeps the gyroscope's offset (no new Calibrating…);
    /// leaving the tab for Auto Send, the background, or a disconnection measures it again. Auto Send on
    /// the Screen tab meanwhile sends its images and runs no sensor.
    @Test func theGyroscopeOffsetIsKeptOnlyAcrossAnAccelerometerRestart() async throws {
        let rig = try await rig(.motion)
        let motion = rig.model.motion
        rig.virtual.startMotion(Self.restWithOffset)
        motion.isAccelerometerOn = true
        motion.isGyroscopeOn = true
        #expect(await calibrates(rig, within: .seconds(2)))
        let offset = try #require(motion.gyroscopeOffset)
        #expect(abs(offset.z - Self.gyroscopeOffset.z) < 0.3)

        // The accelerometer's switch, off then on: ready again without a new calibration.
        motion.isAccelerometerOn = false
        await rig.simulator.advance(by: .milliseconds(500))
        motion.isAccelerometerOn = true
        #expect(await !calibrates(rig, within: .seconds(1)))
        #expect(motion.display.status == nil)
        let kept = try #require(motion.gyroscopeOffset)
        #expect(abs(kept.z - offset.z) < 0.1)

        // Auto Send on the Screen tab: the sensors stop, the drawing is sent.
        await rig.show(.screen)
        #expect(!rig.virtual.isStreamingAcceleration && !rig.virtual.isStreamingRotation)
        rig.model.autoSend.isOn = true
        await rig.draw(2)
        await rig.advance(.seconds(1))
        #expect(rig.receivedImages.last == rig.model.screenDrawing.image.bitmap)
        // Back: both sensors were stopped, the offset is measured again.
        await rig.show(.motion)
        #expect(!rig.model.autoSend.isOn)
        #expect(await calibrates(rig, within: .seconds(2)))
        #expect(motion.display.status == nil)

        // The background, then back.
        rig.model.sceneChanged(to: .background)
        await rig.simulator.advance(by: .milliseconds(500))
        rig.model.sceneChanged(to: .active)
        #expect(await calibrates(rig, within: .seconds(2)))

        // A disconnection, then the reconnection: measured again.
        rig.virtual.leaveRange()
        await rig.simulator.advance(by: .milliseconds(500))
        rig.virtual.returnToRange()
        // XRCKit reconnects by itself; the clock moves on meanwhile.
        #expect(await calibrates(rig, within: .seconds(12)))
        #expect(rig.model.remote.connectionState == .connected)
        #expect(motion.gyroscopeOffset != nil)
        #expect(rig.failures.isEmpty, rig.recentLog)
        rig.virtual.stopMotion()
    }

    /// No reading yet with the sensor on: the wait for readings runs only while the Motion tab is in use, ends
    /// when another tab (here Auto Send's) is used, starts again on return and shows No Data after its
    /// timeout on the remote's clock, and a late first reading ends it.
    @Test func theWaitForReadingsFollowsTheMotionTab() async throws {
        let rig = try await rig(.motion)
        let motion = rig.model.motion
        motion.isAccelerometerOn = true
        await rig.simulator.settle()
        #expect(rig.model.remote.motion.accelerometerState == .on)
        #expect(motion.display.status == .initializing)
        #expect(motion.isWaitingForReadings)

        await rig.show(.screen)
        #expect(!motion.isWaitingForReadings, "no wait while the tab isn't in use")
        rig.model.autoSend.isOn = true
        await rig.draw(1)
        await rig.advance(.seconds(3))
        #expect(rig.receivedImages.last == rig.model.screenDrawing.image.bitmap)
        #expect(!motion.isWaitingForReadings)
        #expect(!rig.model.log.entries.contains { $0.title == "No accelerometer data" }, "nothing reported off the tab")

        await rig.show(.motion)
        #expect(motion.display.status == .initializing, "the wait starts again on return")
        #expect(motion.isWaitingForReadings)
        await rig.simulator.advance(by: MotionMonitor.noDataTimeout - .milliseconds(100))
        #expect(motion.display.status == .initializing)
        await rig.simulator.advance(by: .milliseconds(200))
        #expect(motion.display.status == .noData(.accelerometer))
        #expect(rig.model.log.entries.filter { $0.title == "No accelerometer data" }.count == 1)
        // The first reading, late: ready at once, the wait ends.
        rig.virtual.startMotion(Self.restWithOffset)
        await rig.simulator.advance(by: .milliseconds(200))
        #expect(motion.display.status == nil)
        #expect(motion.display.figure != nil)
        #expect(!motion.isWaitingForReadings)
        rig.virtual.stopMotion()
    }
}
#endif
