#if os(iOS)
import Foundation
import PencilKit
import Testing
@testable import XRCKit
@testable import XRCKitTesting
@testable import XRCKitUI

/// Only the feature in use does its work: the Haptics Loop, Auto Send, the drawing's saving and the Motion
/// tab's status follow the dashboard's activity (tab, background, covering screen, close), disconnections and
/// exclusive operations, and nothing restarts by itself. On XRCKit's real engine with a virtual remote and the
/// simulator's manual clock, which also times the Loop's rests. Counted on what reaches the virtual remote:
/// playbacks and image writes.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct FeatureLifecycleTests {
    static let operation = "Maintenance in progress: the remote is reserved until it ends."

    @MainActor struct Rig {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let model: XRCDashboardModel

        var loop: HapticLoop { model.hapticLoop }
        var autoSend: AutoSendSender { model.autoSend }
        var plays: Int { virtual.playbacks.count }
        var imageWrites: Int { virtual.imageWrites.count }

        func advance(_ duration: Duration) async { await simulator.advance(by: duration) }

        func show(_ tab: DashboardTab) async {
            model.activity.selectedTab = tab
            await simulator.settle()
        }

        /// No play started before the previous one ended.
        var playsNeverOverlap: Bool {
            zip(virtual.playbacks, virtual.playbacks.dropFirst()).allSatisfy { previous, next in
                previous.endedAt.map { $0 <= next.startedAt } ?? false
            }
        }

        /// The Loop running on the Haptics tab, 200 ms vibrations every 2 s, after two plays, in its rest.
        func loopInItsRest() async {
            await show(.haptics)
            model.vibrationDuration = 200
            loop.isEnabled = true
            await model.vibrate()
            await advance(.seconds(3))
            #expect(plays == 2)
            guard case .resting = loop.phase else {
                Issue.record("expected a rest, got \(loop.phase)")
                return
            }
        }

        /// Auto Send on, the drawing shown on the Screen tab, its first image written.
        func autoSendOn() async {
            await show(.screen)
            model.screenDrawing.isShown = true
            await simulator.settle()
            #expect(autoSend.isActive)
            autoSend.isOn = true
            await simulator.settle()
            #expect(virtual.imageWrites.isEmpty, "turning Auto Send on sends nothing")
            model.autoSend.submit(FeatureLifecycleTests.image(1))
            await advance(.seconds(1))
            #expect(autoSend.isOn)
            #expect(virtual.drawnImages.last == FeatureLifecycleTests.image(1).bitmap)
        }
    }

    private func rig(physical: Bool = false, store: ScreenDrawingStore? = nil) async throws -> Rig {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: !physical, log: EventLog(capacity: 5000),
                                      drawingStore: store)
        model.hapticLoop.clock = try #require(simulator.virtualClock)
        await simulator.settle()
        try #require(remote.connectionState == .connected)
        return Rig(simulator: simulator, virtual: virtual, model: model)
    }

    /// A distinct image per `n`: column `n` lit.
    static func image(_ n: Int) -> XRCScreenImage {
        XRCScreenImage { x, _ in x == n % XRCScreenImage.width }
    }

    /// A drawing of `count` horizontal strokes, in canvas coordinates (512 × 256).
    static func drawing(strokes count: Int) -> PKDrawing {
        PKDrawing(strokes: (0..<count).map { index in
            let y = CGFloat(16 + (index * 24) % 224)
            let points = [CGPoint(x: 32, y: y), CGPoint(x: 480, y: y)].enumerated().map { offset, location in
                PKStrokePoint(location: location, timeOffset: TimeInterval(offset) * 0.1,
                              size: CGSize(width: 8, height: 8), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
            }
            return PKStroke(ink: PKInk(.pen, color: .black),
                            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0)))
        })
    }

    /// The ways the user stops using a tab.
    enum Leave: String, CaseIterable, CustomTestStringConvertible {
        case otherTab, background, covered, closed
        var testDescription: String { rawValue }

        var loopReason: String {
            switch self {
            case .otherTab: "Haptics tab left"
            case .background: "App in the background"
            case .covered: "Dashboard covered"
            case .closed: "Dashboard closed"
            }
        }

        var autoSendReason: String {
            switch self {
            case .otherTab: "Screen tab left."
            case .background: "The app went to the background."
            case .covered: "Another screen covers the dashboard."
            case .closed: "The dashboard closed."
            }
        }

        @MainActor func apply(to rig: Rig) async {
            switch self {
            case .otherTab: rig.model.activity.selectedTab = .motion
            case .background:
                rig.model.sceneChanged(to: .inactive)
                rig.model.sceneChanged(to: .background)
            case .covered: rig.model.isCovered = true
            case .closed: rig.model.close()
            }
            await rig.simulator.settle()
        }

        /// Back to the tab left, as the user does: the same tab, the foreground, the covering screen gone.
        @MainActor func undo(on rig: Rig, tab: DashboardTab) async {
            switch self {
            case .otherTab: rig.model.activity.selectedTab = tab
            case .background:
                rig.model.sceneChanged(to: .inactive)
                rig.model.sceneChanged(to: .active)
            case .covered: rig.model.isCovered = false
            case .closed: return
            }
            await rig.simulator.settle()
        }
    }

    // MARK: Loop

    @Test(arguments: Leave.allCases)
    func theLoopStopsForGoodWhenHapticsIsLeft(_ leave: Leave) async throws {
        let rig = try await rig()
        await rig.loopInItsRest()

        await leave.apply(to: rig)
        #expect(!rig.loop.isRunning)
        #expect(rig.loop.lastStop?.reason == leave.loopReason)
        #expect(rig.model.log.entries.contains { $0.title == "Loop stopped" && $0.details.contains(leave.loopReason) })
        // The rest it was in leads to nothing: no delayed repetition, hidden or not.
        await rig.advance(.seconds(20))
        #expect(rig.plays == 2)

        await leave.undo(on: rig, tab: .haptics)
        await rig.advance(.seconds(20))
        #expect(rig.plays == 2, "coming back starts nothing")
        #expect(!rig.loop.isRunning)
        #expect(rig.playsNeverOverlap)
    }

    @Test func aVibrationPlayingWhenHapticsIsLeftFinishesAndNothingFollows() async throws {
        let rig = try await rig()
        await rig.show(.haptics)
        rig.model.vibrationDuration = 1000
        rig.loop.isEnabled = true
        await rig.model.vibrate()
        await rig.advance(.milliseconds(300))
        #expect(rig.loop.phase == .playing)
        #expect(rig.virtual.isVibrating)

        await rig.show(.screen)
        #expect(!rig.loop.isRunning)
        // Firmware 2.1.x can't interrupt it: it finishes on the remote, and the Loop says so.
        #expect(rig.loop.isFinishingLastPlay(rig.model.remote.haptics.current))
        await rig.advance(.seconds(10))
        #expect(rig.plays == 1)
        #expect(rig.virtual.playbacks.first?.endedAt != nil)
        #expect(!rig.virtual.isVibrating)
    }

    @Test func aPlayAskedOutsideHapticsNeverStartsALoop() async throws {
        let rig = try await rig()
        rig.loop.isEnabled = true
        // Not the tab in use: a single play, as with Loop off.
        rig.model.isCovered = true
        await rig.show(.haptics)
        await rig.model.vibrate()
        await rig.advance(.seconds(10))
        #expect(rig.plays == 1)
        #expect(!rig.loop.isRunning)
    }

    @Test func theLoopStopsAtAnExclusiveOperationAndStaysStoppedAfterIt() async throws {
        let rig = try await rig()
        await rig.loopInItsRest()
        rig.model.exclusiveOperation = Self.operation
        #expect(!rig.loop.isRunning)
        #expect(rig.loop.lastStop?.reason == Self.operation)
        // Asked again during the operation: refused, nothing loops.
        await rig.model.vibrate()
        await rig.advance(.seconds(10))
        #expect(rig.plays == 2)
        #expect(!rig.loop.isRunning)

        rig.model.exclusiveOperation = nil
        await rig.advance(.seconds(20))
        #expect(rig.plays == 2)
        #expect(!rig.loop.isRunning)
    }

    @Test func theLoopStopsAtADisconnectionAndNeverResumesAfterTheReconnection() async throws {
        let rig = try await rig()
        await rig.loopInItsRest()
        rig.virtual.leaveRange()
        await rig.advance(.seconds(1))
        #expect(rig.model.remote.connectionState != .connected)
        #expect(!rig.loop.isRunning)

        rig.virtual.returnToRange()
        await rig.advance(.seconds(10))
        #expect(rig.model.remote.connectionState == .connected)
        await rig.advance(.seconds(20))
        #expect(rig.plays == 2)
        #expect(!rig.loop.isRunning)
    }

    // MARK: Auto Send

    @Test(arguments: Leave.allCases)
    func autoSendStopsForGoodWhenScreenIsLeft(_ leave: Leave) async throws {
        let rig = try await rig()
        await rig.autoSendOn()
        let written = rig.imageWrites

        await leave.apply(to: rig)
        #expect(!rig.autoSend.isOn)
        #expect(!rig.autoSend.isActive)
        #expect(rig.autoSend.state == .stopped(leave.autoSendReason))
        // Changes while hidden: neither the editor's nor a late image is sent.
        for n in 2..<12 { rig.autoSend.submit(Self.image(n)) }
        await rig.advance(.seconds(2))
        #expect(rig.imageWrites == written)

        await leave.undo(on: rig, tab: .screen)
        #expect(rig.autoSend.isActive == (leave != .closed))
        #expect(!rig.autoSend.isOn, "never turned back on by itself")
        rig.autoSend.submit(Self.image(20))
        await rig.advance(.seconds(2))
        #expect(rig.imageWrites == written, "nothing sent on return")
        // The remote's screen is left as it was: no clearing (closing releases the remote, which may clear it).
        if leave != .closed { #expect(rig.virtual.screen.content == .image(Self.image(1))) }
    }

    /// Leaving the drawing while a stroke's image waits behind the one being written: the waiting image is
    /// cancelled, Auto Send goes off with the reason, the image being written finishes and nothing follows,
    /// the drawing is kept, the remote's screen isn't cleared, and nothing is sent on return.
    @Test(arguments: Leave.allCases)
    func leavingTheDrawingCancelsTheWaitingImageAndKeepsTheDrawing(_ leave: Leave) async throws {
        let rig = try await rig()
        await rig.autoSendOn()
        rig.virtual.faults.writeResponseDelay = .milliseconds(30)
        rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: 1))
        await rig.model.screenDrawing.waitForConversion()
        await rig.simulator.settle()
        let beingWritten = rig.model.screenDrawing.image
        rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: 2))
        await rig.model.screenDrawing.waitForConversion()
        await rig.simulator.settle()
        let waiting = rig.model.screenDrawing.image
        #expect(rig.autoSend.state == .waiting, "the second stroke's image waits behind the first one's")
        #expect(rig.model.remote.screen.pending == .image(waiting))
        let written = rig.imageWrites

        await leave.apply(to: rig)
        #expect(!rig.autoSend.isOn)
        #expect(rig.model.remote.screen.pending == nil, "no image left waiting for its turn")
        await rig.advance(.seconds(2))
        #expect(rig.autoSend.state == .stopped(leave.autoSendReason))
        #expect(!rig.virtual.drawnImages.contains(waiting.bitmap))
        if leave != .closed {
            // The image being written finished; nothing followed it, and the screen keeps it.
            #expect(rig.virtual.drawnImages.last == beingWritten.bitmap)
            #expect(rig.virtual.screen.content == .image(beingWritten), "the remote's screen isn't cleared")
        }
        let afterStop = rig.imageWrites
        #expect(afterStop >= written)
        // The drawing is kept, both strokes.
        #expect(rig.model.screenDrawing.drawing.strokes.count == 2)
        #expect(rig.model.screenDrawing.image == waiting)

        await leave.undo(on: rig, tab: .screen)
        rig.model.screenDrawing.isShown = true
        await rig.simulator.settle()
        #expect(!rig.autoSend.isOn, "never turned back on by itself")
        rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: 3))
        await rig.model.screenDrawing.waitForConversion()
        await rig.advance(.seconds(2))
        #expect(rig.imageWrites == afterStop, "nothing sent on return")
    }

    @Test func choosingTextStopsAutoSendAndAConversionEndingAfterwardsSendsNothing() async throws {
        let rig = try await rig()
        await rig.autoSendOn()
        let written = rig.imageWrites

        // A stroke, then Text before its conversion ends.
        rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: 3))
        rig.model.screenDrawing.isShown = false
        #expect(!rig.autoSend.isOn)
        #expect(rig.autoSend.state == .stopped("The drawing is no longer shown."))
        await rig.model.screenDrawing.waitForConversion()
        await rig.advance(.seconds(2))
        #expect(rig.imageWrites == written)
        // The drawing is kept, converted for the preview.
        #expect(!rig.model.screenDrawing.isEmpty)
        #expect(rig.model.screenDrawing.image != .blank)

        // Back to Drawing: nothing is sent, the drawing is still there.
        rig.model.screenDrawing.isShown = true
        await rig.advance(.seconds(2))
        #expect(rig.imageWrites == written)
        #expect(!rig.model.screenDrawing.isEmpty)
    }

    @Test func autoSendStopsAtADisconnectionAndSendsNothingAfterTheReconnection() async throws {
        let rig = try await rig()
        await rig.autoSendOn()
        rig.virtual.leaveRange()
        await rig.advance(.seconds(1))
        #expect(!rig.autoSend.isOn)
        #expect(rig.autoSend.state == .stopped("The remote disconnected."))

        rig.virtual.returnToRange()
        await rig.advance(.seconds(10))
        #expect(rig.model.remote.connectionState == .connected)
        let written = rig.imageWrites
        rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: 2))
        await rig.model.screenDrawing.waitForConversion()
        rig.autoSend.submit(Self.image(30))
        await rig.advance(.seconds(2))
        #expect(rig.imageWrites == written)
        #expect(rig.model.remote.screen.lastContent == nil)
    }

    @Test func autoSendStopsAtAnExclusiveOperationAndCantBeTurnedOnDuringIt() async throws {
        let rig = try await rig()
        await rig.autoSendOn()
        let written = rig.imageWrites
        rig.model.exclusiveOperation = Self.operation
        #expect(!rig.autoSend.isOn)
        #expect(rig.autoSend.state == .stopped(Self.operation))
        rig.autoSend.isOn = true
        #expect(!rig.autoSend.isOn)
        rig.autoSend.submit(Self.image(40))
        await rig.advance(.seconds(2))
        #expect(rig.imageWrites == written)

        rig.model.exclusiveOperation = nil
        await rig.advance(.seconds(2))
        #expect(!rig.autoSend.isOn)
        #expect(rig.imageWrites == written)
    }

    // MARK: Haptics and Screen

    /// The Loop and Auto Send never run together (two tabs); a vibration the Loop left playing delays the
    /// screen (firmware 2.1.x draws nothing while it vibrates), then the image is written, and nothing plays.
    @Test func anImageDuringTheLoopsLastVibrationWaitsForItsEnd() async throws {
        let rig = try await rig()
        await rig.show(.haptics)
        rig.model.vibrationDuration = 1000
        rig.loop.isEnabled = true
        await rig.model.vibrate()
        await rig.advance(.milliseconds(200))
        #expect(rig.virtual.isVibrating)

        await rig.show(.screen)
        #expect(!rig.loop.isRunning)
        rig.model.screenDrawing.isShown = true
        await rig.simulator.settle()
        rig.autoSend.isOn = true
        rig.autoSend.submit(Self.image(7))
        await rig.advance(.milliseconds(300))
        #expect(rig.virtual.isVibrating)
        #expect(rig.virtual.drawnImages.isEmpty, "no image while the remote vibrates")

        await rig.advance(.seconds(2))
        #expect(rig.virtual.drawnImages.last == Self.image(7).bitmap)
        #expect(rig.plays == 1)
        #expect(rig.autoSend.isOn)
    }

    // MARK: Saving the drawing

    @Test func theDrawingIsSavedAtOnceInTheBackgroundAndAtClose() async throws {
        let folder = URL.temporaryDirectory.appending(path: "FeatureLifecycleTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ScreenDrawingStore(url: folder.appending(path: "ScreenDrawing.json"))
        let rig = try await rig(store: store)
        await rig.show(.screen)
        rig.model.screenDrawing.isShown = true

        rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: 1))
        #expect(!FileManager.default.fileExists(atPath: store.url.path(percentEncoded: false)), "saved a moment later")
        rig.model.sceneChanged(to: .background)
        guard case .drawing(let saved, _) = store.load() else {
            Issue.record("nothing saved in the background")
            return
        }
        #expect(saved.strokes.count == 1)

        rig.model.sceneChanged(to: .active)
        rig.model.screenDrawing.drawingChanged(Self.drawing(strokes: 2))
        rig.model.close()
        guard case .drawing(let closed, _) = store.load() else {
            Issue.record("nothing saved at close")
            return
        }
        #expect(closed.strokes.count == 2)
        // Saved, not sent: Auto Send was off.
        #expect(rig.virtual.imageWrites.isEmpty)
    }

    // MARK: Motion

    /// The status shown while the figure gets ready is the engine's after a suspension: nothing while hidden,
    /// a fresh start on return (no stale "Keep the remote still."), one stream of each kind.
    @Test func theMotionStatusStartsAfreshAfterASuspension() async throws {
        let rig = try await rig()
        let handHeld = XRCMotionScenario.flat().noise(acceleration: 0.01, rotationRate: 3, seed: 4)
        let rest = XRCMotionScenario.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 3)
        let monitor = rig.model.motion
        await rig.show(.motion)
        monitor.isAccelerometerOn = true
        monitor.isGyroscopeOn = true
        rig.virtual.startMotion(handHeld)
        await rig.advance(.seconds(4))
        #expect(monitor.readout().status == .calibrating(needsStillness: true))

        await rig.show(.haptics)
        #expect(monitor.readout().status == nil)
        #expect(!monitor.isCalibrationSlow)
        #expect(rig.model.remote.motion.streamCount == 0)
        await rig.advance(.seconds(4))
        #expect(!monitor.isCalibrationSlow, "no wait counted while hidden")

        rig.virtual.startMotion(rest)
        await rig.show(.motion)
        #expect(rig.model.remote.motion.streamCount == 3, "accelerometer, orientation and gyroscope: no duplicate")
        let firstStatus = monitor.readout().status
        #expect(firstStatus == .initializing || firstStatus == .calibrating(needsStillness: false))
        await rig.advance(.seconds(3))
        #expect(monitor.readout().status == nil)
        #expect(monitor.attitude?.isCalibrated == true)
        rig.virtual.stopMotion()
    }

    // MARK: Random switches

    /// A seeded random walk through tabs, Drawing shown or not, covering, background, exclusive operations,
    /// Loop and Auto Send turned on, images and time: after every step, the Loop runs only on Haptics in
    /// use, Auto Send only on the drawing in use, neither during an operation; at the end, nothing keeps
    /// playing or sending.
    @Test(arguments: [UInt64(1), 7, 42])
    func randomSwitchesNeverLeaveAFeatureRunningOutsideItsTab(seed: UInt64) async throws {
        let rig = try await rig()
        rig.model.vibrationDuration = 200
        rig.loop.interval = .milliseconds(500)
        var random = SplitMix64(seed: seed)
        var isBackground = false
        var images = 0

        for step in 0..<250 {
            switch random.next(below: 9) {
            case 0: rig.model.activity.selectedTab = DashboardTab.allCases[random.next(below: DashboardTab.allCases.count)]
            case 1: rig.model.screenDrawing.isShown.toggle()
            case 2: rig.model.isCovered.toggle()
            case 3:
                isBackground.toggle()
                rig.model.sceneChanged(to: .inactive)
                rig.model.sceneChanged(to: isBackground ? .background : .active)
            case 4: rig.model.exclusiveOperation = rig.model.exclusiveOperation == nil ? Self.operation : nil
            case 5:
                rig.loop.isEnabled = true
                if !rig.model.remote.haptics.isPlaying || rig.loop.isRunning { await rig.model.vibrate() }
            case 6: rig.autoSend.isOn = true
            case 7:
                images += 1
                rig.autoSend.submit(Self.image(images))
            default: await rig.advance(.milliseconds(random.next(below: 600)))
            }
            await rig.simulator.settle()

            let active = rig.model.activity.activeTab
            let comment: Comment = "seed \(seed), step \(step)"
            if active != .haptics || rig.model.exclusiveOperation != nil { #expect(!rig.loop.isRunning, comment) }
            if active != .screen || !rig.model.screenDrawing.isShown || rig.model.exclusiveOperation != nil {
                #expect(!rig.autoSend.isOn, comment)
            }
            #expect(rig.autoSend.isActive == (active == .screen && rig.model.screenDrawing.isShown), comment)
        }
        #expect(rig.playsNeverOverlap)

        // Back on the Remote tab, in the foreground, free: nothing plays or sends any more.
        rig.model.exclusiveOperation = nil
        rig.model.isCovered = false
        rig.model.sceneChanged(to: .active)
        await rig.show(.remote)
        await rig.advance(.seconds(5))
        let plays = rig.plays
        let writes = rig.imageWrites
        await rig.advance(.seconds(30))
        #expect(rig.plays == plays)
        #expect(rig.imageWrites == writes)
        #expect(!rig.loop.isRunning && !rig.autoSend.isOn)
        #expect(rig.autoSend.state != .sending && rig.autoSend.state != .waiting)
        #expect(!rig.virtual.isVibrating)
    }

    /// Rapid images while Auto Send is on: XRCKit's queue keeps one waiting, so far fewer images are
    /// written than submitted, and the last one is on the screen.
    @Test func rapidImagesDontBuildUp() async throws {
        let rig = try await rig()
        await rig.autoSendOn()
        let written = rig.virtual.drawnImages.count
        for n in 100..<200 {
            rig.autoSend.submit(Self.image(n))
            await rig.simulator.settle()
        }
        #expect(rig.autoSend.state == .waiting || rig.autoSend.state == .sending)
        await rig.advance(.seconds(2))
        #expect(rig.virtual.drawnImages.count - written <= 3)
        #expect(rig.virtual.drawnImages.last == Self.image(199).bitmap)
        #expect(rig.autoSend.state == .idle)
    }
}

/// A small seeded generator: the same walk at every run.
private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(below bound: Int) -> Int { Int(next() % UInt64(bound)) }
}
#endif
