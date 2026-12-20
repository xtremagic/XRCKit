#if os(iOS)
import CoreGraphics
import Foundation
import PencilKit
import Testing
import UIKit
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// Send Drawing and Auto Send on a virtual remote: what reaches the screen, when, how often, and what stops
/// it. Strokes go through the canvas's delegate (``DrawingCanvasView/Coordinator``) as PencilKit drives it,
/// or through the editor's entry the delegate calls (``ScreenDrawingEditor/drawingChanged(_:)``).
@MainActor
struct AutoSendTests {
    // MARK: Helpers

    /// A straight stroke from `from` to `to`, in canvas points (4 pt per screen pixel).
    private static func line(_ from: CGPoint, _ to: CGPoint, pixels: Int = 1) -> PKStroke {
        let width = ScreenDrawingCanvas.penWidth(pixels: pixels)
        let length = hypot(to.x - from.x, to.y - from.y)
        let count = max(Int((length / 4).rounded(.up)), 1)
        let points = (0...count).map { index in
            let t = CGFloat(index) / CGFloat(count)
            return PKStrokePoint(location: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t),
                                 timeOffset: TimeInterval(index) * 0.01, size: CGSize(width: width, height: width),
                                 opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))
    }

    /// A horizontal line across the screen on pixel row `row`.
    private static func row(_ row: Int) -> PKStroke {
        let y = CGFloat(row) * 4 + 2
        return line(CGPoint(x: -20, y: y), CGPoint(x: 532, y: y))
    }

    /// The drawing of rows `0..<count`, one stroke each.
    private static func rows(_ count: Int) -> PKDrawing {
        PKDrawing(strokes: (0..<count).map(row))
    }

    private static func image(_ drawing: PKDrawing) throws -> XRCScreenImage {
        try ScreenDrawingRasterizer.inkImageNow(of: drawing)
    }

    /// A distinct image per `n`: column `n` lit.
    private static func image(_ n: Int) -> XRCScreenImage {
        XRCScreenImage { x, _ in x == n % XRCScreenImage.width }
    }

    private func ms(_ value: Int) -> Duration { .milliseconds(value) }

    /// A model connected to a virtual remote, with the drawing shown on the Screen tab. `writeDelay` keeps
    /// each Bluetooth write in flight for that long, so that a transfer takes time.
    @MainActor
    private final class Rig {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let model: XRCDashboardModel
        /// Every image handed to XRCKit, automatic or not.
        private(set) var sent: [XRCScreenImage] = []

        var editor: ScreenDrawingEditor { model.screenDrawing }
        var autoSend: AutoSendSender { model.autoSend }
        var titles: [String] { model.log.entries.map(\.title) }

        init(writeDelay: Duration = .zero, drawingStore: ScreenDrawingStore? = nil) async throws {
            simulator = XRCSimulator()
            virtual = simulator.addRemote(firmware: .v2_1_2)
            let remote = try await simulator.makeRemote(connectedTo: virtual)
            model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 300),
                                      drawingStore: drawingStore)
            model.activity.selectedTab = .screen
            model.screenDrawing.isShown = true
            await model.screenDrawing.waitForConversion()
            await simulator.settle()
            virtual.faults.writeResponseDelay = writeDelay
            virtual.clearHistory()
            let forward = model.autoSend.onSend
            model.autoSend.onSend = { [weak self] image in
                self?.sent.append(image)
                forward?(image)
            }
        }

        /// A finished stroke reported by the canvas, converted and passed on.
        func stroke(_ drawing: PKDrawing) async {
            editor.drawingChanged(drawing)
            await settleDrawing()
        }

        func settleDrawing() async {
            await editor.waitForConversion()
            await simulator.settle()
        }

        func advance(_ duration: Duration) async { await simulator.advance(by: duration) }
    }

    /// The canvas's delegate on a full-size canvas (one view point per canvas point), driven as PencilKit
    /// drives it, and refreshed as SwiftUI refreshes it after each change.
    @MainActor
    private final class Canvas {
        let view = ScreenCanvasView(frame: CGRect(origin: .zero, size: ScreenDrawingCanvas.size))
        let coordinator = DrawingCanvasView.Coordinator()
        let editor: ScreenDrawingEditor

        init(_ editor: ScreenDrawingEditor) {
            self.editor = editor
            view.setNeedsLayout()
            view.layoutIfNeeded()
            refresh()
        }

        /// What `updateUIView` does.
        func refresh() {
            coordinator.update(drawing: editor.drawing,
                               tool: { [editor] scale in editor.canvasTool(scale: scale) },
                               onChange: { [editor] drawing in editor.drawingChanged(drawing) })
            coordinator.sync(view)
        }

        func begin() { coordinator.canvasViewDidBeginUsingTool(view) }
        /// The canvas's drawing changes (a stroke added, strokes erased) and PencilKit says so.
        func change(to drawing: PKDrawing) {
            view.drawing = drawing
            coordinator.canvasViewDrawingDidChange(view)
            refresh()
        }
        func end() {
            coordinator.canvasViewDidEndUsingTool(view)
            refresh()
        }
    }

    // MARK: Manual

    @Test func autoSendIsOffByDefaultAndNothingIsSentWhileDrawing() async throws {
        let rig = try await Rig()
        #expect(!rig.autoSend.isOn)
        await rig.stroke(Self.rows(1))
        await rig.stroke(Self.rows(2))
        rig.editor.undo()
        await rig.settleDrawing()
        rig.editor.redo()
        await rig.settleDrawing()
        rig.editor.isInverted = true
        rig.editor.clear()
        await rig.settleDrawing()
        await rig.advance(.seconds(2))
        #expect(rig.sent.isEmpty)
        #expect(rig.virtual.imageWrites.isEmpty)
        #expect(rig.model.remote.screen.lastContent == nil)
        #expect(rig.autoSend.state == .idle)
    }

    @Test func sendDrawingSendsTheDrawingOnceAndLogsIt() async throws {
        let rig = try await Rig()
        rig.editor.isInverted = true   // an all-lit image
        await rig.simulator.settle()
        #expect(rig.virtual.imageWrites.isEmpty)
        try await rig.simulator.run { await rig.model.sendDrawing() }
        #expect(rig.virtual.drawnImages == [XRCScreenImage.allLit.bitmap])
        #expect(rig.virtual.screen.content == .image(.allLit))
        #expect(rig.model.requestedScreenContent == .image(.allLit))
        #expect(rig.titles.last == "Drawing accepted")
        // Sending again sends again: the user asked for it.
        try await rig.simulator.run { await rig.model.sendDrawing() }
        #expect(rig.virtual.drawnImages.count == 2)
        await rig.advance(.seconds(1))
        #expect(rig.virtual.drawnImages.count == 2)
    }

    @Test func sendDrawingWorksWithAutoSendOn() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(1))
        await rig.advance(ms(500))
        try await rig.simulator.run { await rig.model.sendDrawing() }
        #expect(rig.virtual.drawnImages.count == 2)
        #expect(rig.autoSend.isOn)
    }

    // MARK: Strokes

    @Test func turningAutoSendOnSendsNothing() async throws {
        let rig = try await Rig()
        await rig.stroke(Self.rows(3))
        rig.editor.isInverted = true
        rig.autoSend.isOn = true
        await rig.advance(.seconds(2))
        #expect(rig.autoSend.isOn)
        #expect(rig.sent.isEmpty)
        #expect(rig.virtual.imageWrites.isEmpty)
        #expect(rig.titles.contains("Auto Send on"))
    }

    /// A 5 s stroke: PencilKit reports nothing while the finger is down, so nothing is sent; one image
    /// follows when it lifts, whether PencilKit reports the drawing before or after the tool's end.
    @Test(arguments: [false, true])
    func aLongStrokeSendsNothingUntilItEndsThenOnce(changeBeforeEnd: Bool) async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        let canvas = Canvas(rig.editor)
        canvas.begin()
        for _ in 0..<50 {
            await rig.advance(ms(100))
        }
        #expect(rig.sent.isEmpty)
        #expect(rig.virtual.imageWrites.isEmpty)
        let drawn = Self.rows(4)
        if changeBeforeEnd {
            canvas.change(to: drawn)
            await rig.settleDrawing()
            #expect(rig.sent.isEmpty, "reported while the tool is in use: waits for its end")
            canvas.end()
        } else {
            canvas.end()
            canvas.change(to: drawn)
        }
        await rig.settleDrawing()
        await rig.advance(ms(500))
        let expected = try Self.image(drawn)
        #expect(rig.sent == [expected])
        #expect(rig.virtual.drawnImages == [expected.bitmap])
        #expect(rig.editor.canUndo)
    }

    @Test func eachStrokeSendsOnceAndAnEchoSendsNothing() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        let canvas = Canvas(rig.editor)
        for count in 1...3 {
            canvas.begin()
            canvas.end()
            canvas.change(to: Self.rows(count))
            await rig.settleDrawing()
            await rig.advance(ms(400))
            #expect(rig.sent.count == count)
        }
        // The canvas reporting the drawing it already has, the editor receiving it again.
        canvas.coordinator.canvasViewDrawingDidChange(canvas.view)
        rig.editor.drawingChanged(rig.editor.drawing)
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.sent.count == 3)
        #expect(rig.virtual.screen.content == .image(try Self.image(Self.rows(3))))
        #expect(rig.autoSend.acknowledgedCount == 3)
        // Automatic sends aren't logged one by one.
        #expect(!rig.titles.contains("Drawing accepted"))
    }

    /// The canvas re-created by SwiftUI (or Undo, Redo, a restored drawing) assigns the editor's drawing:
    /// PencilKit's report of it, at once or later, isn't a stroke.
    @Test func assigningTheDrawingToTheCanvasSendsNothing() async throws {
        let rig = try await Rig()
        await rig.stroke(Self.rows(2))
        rig.autoSend.isOn = true
        let canvas = Canvas(rig.editor)
        canvas.coordinator.canvasViewDrawingDidChange(canvas.view)
        let again = Canvas(rig.editor)
        again.coordinator.canvasViewDrawingDidChange(again.view)
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.sent.isEmpty)
        #expect(rig.editor.canUndo)
        rig.editor.undo()
        await rig.settleDrawing()
        // Undo sends, and the canvas showing the undone drawing doesn't send again.
        canvas.refresh()
        canvas.coordinator.canvasViewDrawingDidChange(canvas.view)
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.sent == [.blank])
        #expect(rig.editor.isEmpty)
    }

    /// The eraser changes the drawing during its gesture: one image when it lifts, the drawing it leaves.
    @Test func anErasureSendsOnceWhenTheEraserLifts() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        let before = Self.rows(4)
        await rig.stroke(before)
        await rig.advance(ms(500))
        #expect(rig.sent.count == 1)
        let canvas = Canvas(rig.editor)
        rig.editor.tool = .eraser
        canvas.refresh()
        canvas.begin()
        for count in [3, 2, 1] {
            canvas.change(to: Self.rows(count))
            await rig.settleDrawing()
            await rig.advance(ms(300))
        }
        #expect(rig.sent.count == 1, "nothing during the erasure")
        canvas.end()
        await rig.settleDrawing()
        await rig.advance(ms(500))
        let expected = try Self.image(Self.rows(1))
        #expect(rig.sent.count == 2)
        #expect(rig.sent.last == expected)
        #expect(rig.virtual.screen.content == .image(expected))
        // One Undo step for the whole erasure.
        rig.editor.undo()
        #expect(rig.editor.drawing == before)
    }

    @Test func undoAndRedoSend() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(1))
        await rig.stroke(Self.rows(2))
        await rig.advance(.seconds(1))
        let one = try Self.image(Self.rows(1)), two = try Self.image(Self.rows(2))
        #expect(rig.virtual.screen.content == .image(two))
        rig.editor.undo()
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.virtual.screen.content == .image(one))
        rig.editor.redo()
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.virtual.screen.content == .image(two))
        #expect(rig.sent.suffix(2) == [one, two])
    }

    /// Clear Drawing never sends: the remote keeps its image, also when a stroke was still converting.
    @Test func clearDrawingSendsNothingAndTheRemoteKeepsItsImage() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(2))
        await rig.advance(.seconds(1))
        let shown = try Self.image(Self.rows(2))
        #expect(rig.sent == [shown])
        rig.editor.clear()
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.sent == [shown])
        #expect(rig.virtual.screen.content == .image(shown))
        #expect(rig.editor.isEmpty)
        // A stroke cleared before its conversion ends: nothing is sent for either.
        rig.editor.drawingChanged(Self.rows(5))
        rig.editor.clear()
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.sent == [shown])
        // Clear Drawing can be undone, which sends.
        rig.editor.undo()
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.sent.last == (try Self.image(Self.rows(5))))
    }

    @Test func invertWidthAndToolSendNothing() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(2))
        await rig.advance(.seconds(1))
        #expect(rig.sent.count == 1)
        rig.editor.isInverted = true
        rig.editor.lineWidth = 6
        rig.editor.tool = .eraser
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.sent.count == 1)
        // The next stroke sends the drawing as the preview shows it, inverted.
        await rig.stroke(Self.rows(3))
        await rig.advance(.seconds(1))
        #expect(rig.sent.last == (try Self.image(Self.rows(3))).inverted())
    }

    @Test func clearScreenClearsTheRemoteOnlyWhenAsked() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(2))
        await rig.advance(.seconds(1))
        try await rig.simulator.run { await rig.model.clearScreen() }
        #expect(rig.virtual.screen.content == .blank)
        #expect(rig.autoSend.isOn)
        #expect(!rig.editor.isEmpty, "the drawing stays")
        // The next stroke is sent: the screen no longer shows the drawing.
        await rig.stroke(Self.rows(3))
        await rig.advance(.seconds(1))
        #expect(rig.virtual.screen.content == .image(try Self.image(Self.rows(3))))
    }

    /// A stroke that leaves the image as the remote shows it (outside the screen, too fine) sends nothing.
    @Test func anImageTheScreenAlreadyShowsIsNotSentAgain() async throws {
        let rig = try await Rig()
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(2))
        await rig.advance(.seconds(1))
        #expect(rig.sent.count == 1)
        let outside = Self.line(CGPoint(x: 10, y: -200), CGPoint(x: 300, y: -200))
        await rig.stroke(PKDrawing(strokes: Self.rows(2).strokes + [outside]))
        rig.autoSend.submit(try Self.image(Self.rows(2)))
        await rig.advance(.seconds(1))
        #expect(rig.sent.count == 1)
        #expect(rig.virtual.drawnImages.count == 1)
    }

    /// Strokes faster than the remote: XRCKit writes one image and keeps one waiting, the newest replaces
    /// it, and the last stroke is the last image shown.
    @Test func quickStrokesSendTheFirstAndTheLastWithOneWaitingAtMost() async throws {
        // 7 writes of 30 ms: a transfer takes about 210 ms, then XRCKit waits 200 ms.
        let rig = try await Rig(writeDelay: ms(30))
        rig.autoSend.isOn = true
        rig.editor.drawingChanged(Self.rows(1))
        await rig.settleDrawing()
        await rig.advance(ms(10))
        #expect(rig.autoSend.state == .sending)
        for count in 2...8 {
            await rig.stroke(Self.rows(count))
            #expect(rig.autoSend.state == .waiting)
            #expect(rig.model.remote.screen.transfer != nil)
        }
        await rig.advance(.seconds(2))
        let first = try Self.image(Self.rows(1)), last = try Self.image(Self.rows(8))
        #expect(rig.sent.count == 8, "one request per stroke")
        #expect(rig.virtual.drawnImages == [first.bitmap, last.bitmap])
        #expect(rig.virtual.screen.content == .image(last))
        #expect(rig.autoSend.state == .idle)
        // One reset, then 6 packets of at most 182 bytes per image.
        #expect(rig.virtual.imageWrites.count == 13)
    }

    /// A stroke every 500 ms for 5 s, each written at XRCKit's pace: every one arrives, in order.
    @Test func strokesAtAHumanPaceAreAllShown() async throws {
        let rig = try await Rig(writeDelay: ms(20))
        rig.autoSend.isOn = true
        for count in 1...10 {
            await rig.stroke(Self.rows(count))
            await rig.advance(ms(500))
        }
        await rig.advance(.seconds(1))
        let expected = try (1...10).map { try Self.image(Self.rows($0)).bitmap }
        #expect(rig.virtual.drawnImages == expected)
    }

    // MARK: Stops

    @Test func turningAutoSendOffCancelsTheImageWaitingAndLetsTheOneBeingWrittenFinish() async throws {
        let rig = try await Rig(writeDelay: ms(30))
        rig.autoSend.isOn = true
        rig.autoSend.submit(Self.image(1))
        await rig.advance(ms(40))
        rig.autoSend.submit(Self.image(2))
        await rig.simulator.settle()
        #expect(rig.autoSend.state == .waiting)
        rig.autoSend.isOn = false
        await rig.advance(.seconds(2))
        #expect(rig.virtual.drawnImages == [Self.image(1).bitmap])
        #expect(rig.virtual.screen.receivedImageByteCount == 0)
        #expect(rig.autoSend.state == .idle)
        await rig.stroke(Self.rows(3))
        await rig.advance(.seconds(1))
        #expect(rig.virtual.drawnImages.count == 1)
        #expect(rig.titles.last == "Auto Send off")
    }

    enum Leave: CaseIterable, Sendable {
        case text, otherTab, background, covered

        var reason: String {
            switch self {
            case .text: "The drawing is no longer shown."
            case .otherTab: "Screen tab left."
            case .background: "The app went to the background."
            case .covered: "Another screen covers the dashboard."
            }
        }

        @MainActor func apply(to model: XRCDashboardModel) {
            switch self {
            case .text: model.screenDrawing.isShown = false
            case .otherTab: model.activity.selectedTab = .haptics
            case .background: model.activity.isForeground = false
            case .covered: model.isCovered = true
            }
        }

        @MainActor func undo(on model: XRCDashboardModel) {
            switch self {
            case .text: model.screenDrawing.isShown = true
            case .otherTab: model.activity.selectedTab = .screen
            case .background: model.activity.isForeground = true
            case .covered: model.isCovered = false
            }
        }
    }

    /// Leaving the drawing (Text or Image, another tab, the background, a covering screen) while an image is
    /// written and another waits: Auto Send goes off, the waiting image is cancelled, the one being written
    /// finishes, the remote isn't cleared, the drawing is kept; coming back resumes nothing.
    @Test(arguments: Leave.allCases)
    func leavingTheDrawingStopsAutoSendForGood(_ leave: Leave) async throws {
        let rig = try await Rig(writeDelay: ms(30))
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(1))
        await rig.advance(ms(40))
        let second = Self.rows(2)
        await rig.stroke(second)
        #expect(rig.autoSend.state == .waiting)
        leave.apply(to: rig.model)
        #expect(!rig.autoSend.isOn)
        await rig.advance(.seconds(2))
        let first = try Self.image(Self.rows(1))
        #expect(rig.virtual.drawnImages == [first.bitmap])
        #expect(rig.virtual.screen.content == .image(first), "the remote's screen isn't cleared")
        #expect(rig.autoSend.state == .stopped(leave.reason))
        #expect(rig.titles.contains("Auto Send stopped"))
        #expect(rig.editor.drawing == second, "the drawing is kept")
        leave.undo(on: rig.model)
        await rig.stroke(Self.rows(3))
        await rig.advance(.seconds(1))
        #expect(!rig.autoSend.isOn, "never turned back on by itself")
        #expect(rig.virtual.drawnImages.count == 1)
    }

    @Test func autoSendCantStartWhileTheDrawingIsHidden() async throws {
        let rig = try await Rig()
        rig.editor.isShown = false
        rig.autoSend.isOn = true
        await rig.advance(.seconds(1))
        #expect(!rig.autoSend.isOn)
        #expect(rig.autoSend.state == .stopped("The drawing isn't shown."))
        #expect(rig.virtual.imageWrites.isEmpty)
    }

    /// A disconnection while an image is written and another waits: Auto Send stops, nothing is written,
    /// the drawing is kept. Back in range and reconnected: nothing is sent, Auto Send stays off; turned on
    /// again, it sends at the next stroke only, even the image shown before (the screen was cleared).
    @Test func aDisconnectionStopsAutoSendAndTheReconnectionSendsNothing() async throws {
        let rig = try await Rig(writeDelay: ms(30))
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(1))
        await rig.advance(ms(40))
        let second = Self.rows(2)
        await rig.stroke(second)
        rig.virtual.leaveRange()
        await rig.simulator.settle()
        #expect(!rig.autoSend.isOn)
        #expect(rig.autoSend.state == .stopped("The remote disconnected."))
        #expect(rig.virtual.drawnImages.isEmpty)
        #expect(rig.editor.drawing == second)

        rig.virtual.faults.writeResponseDelay = .zero
        rig.virtual.returnToRange()
        try await rig.simulator.run { try await rig.model.remote.waitUntilConnected(timeout: .seconds(30)) }
        await rig.advance(.seconds(2))
        #expect(rig.virtual.drawnImages.isEmpty)
        #expect(!rig.autoSend.isOn)
        #expect(rig.model.remote.screen.lastContent == nil)

        rig.autoSend.isOn = true
        await rig.advance(.seconds(1))
        #expect(rig.virtual.drawnImages.isEmpty, "turning it on sends nothing")
        rig.editor.undo()   // back to the first stroke's drawing
        await rig.settleDrawing()
        await rig.advance(.seconds(1))
        #expect(rig.virtual.drawnImages == [try Self.image(Self.rows(1)).bitmap])
    }

    @Test func autoSendIsRefusedWhileDisconnected() async throws {
        let rig = try await Rig()
        rig.model.disconnect()
        await rig.simulator.settle()
        rig.autoSend.isOn = true
        #expect(!rig.autoSend.isOn)
        #expect(rig.autoSend.state == .stopped("The remote isn't connected."))
        #expect(rig.titles.last == "Auto Send refused")
        await rig.stroke(Self.rows(2))
        #expect(rig.virtual.imageWrites.isEmpty)
    }

    @Test func anExclusiveOperationStopsAutoSendAndRefusesBothModes() async throws {
        let rig = try await Rig(writeDelay: ms(30))
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(1))
        await rig.advance(ms(40))
        await rig.stroke(Self.rows(2))
        rig.model.exclusiveOperation = "An operation needs the remote."
        #expect(!rig.autoSend.isOn)
        await rig.stroke(Self.rows(3))
        await rig.model.sendDrawing()
        rig.autoSend.isOn = true
        #expect(!rig.autoSend.isOn)
        await rig.advance(.seconds(2))
        // Only the image already being written when the operation began.
        #expect(rig.virtual.drawnImages == [try Self.image(Self.rows(1)).bitmap])
        #expect(rig.autoSend.state == .stopped("An operation needs the remote."))
        #expect(rig.titles.contains("Drawing refused"))
        rig.model.exclusiveOperation = nil
        await rig.advance(.seconds(1))
        #expect(!rig.autoSend.isOn, "never turned back on by itself")
        rig.autoSend.isOn = true
        #expect(rig.autoSend.isOn)
        #expect(rig.virtual.drawnImages.count == 1)
    }

    @Test func aRefusedWriteStopsAutoSendWithoutRetrying() async throws {
        let rig = try await Rig()
        rig.virtual.faults.refusesCommands = .busy
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(1))
        await rig.advance(.seconds(2))
        #expect(!rig.autoSend.isOn)
        #expect(rig.titles.contains("Auto Send failed"))
        let attempts = rig.virtual.refusals.count
        await rig.stroke(Self.rows(2))
        await rig.advance(.seconds(2))
        #expect(rig.virtual.refusals.count == attempts)
        #expect(rig.virtual.drawnImages.isEmpty)
    }

    @Test func closingTheDashboardStopsAutoSend() async throws {
        let rig = try await Rig(writeDelay: ms(30))
        rig.autoSend.isOn = true
        await rig.stroke(Self.rows(1))
        rig.model.close()
        await rig.stroke(Self.rows(2))
        await rig.advance(.seconds(2))
        #expect(!rig.autoSend.isOn)
        #expect(!rig.virtual.drawnImages.contains(try Self.image(Self.rows(2)).bitmap))
    }

    // MARK: Restored drawing

    /// A drawing restored at launch (PencilKit's file format) is shown, never sent: not at launch, not
    /// when Auto Send is turned on, not after a reconnection. The next stroke is.
    @Test func aRestoredDrawingIsNeverSentByItself() async throws {
        struct PencilKitFile: Encodable {
            let drawingData: Data
            let lineWidth: Int
            let isInverted: Bool
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "AutoSendTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "ScreenDrawing.json")
        let restored = Self.rows(3)
        try JSONEncoder().encode(PencilKitFile(drawingData: restored.dataRepresentation(), lineWidth: 2,
                                               isInverted: false)).write(to: url)

        let rig = try await Rig(drawingStore: ScreenDrawingStore(url: url))
        #expect(rig.editor.drawing.strokes.count == 3)
        #expect(rig.editor.image == (try Self.image(restored)))
        rig.autoSend.isOn = true
        _ = Canvas(rig.editor)
        await rig.settleDrawing()
        await rig.advance(.seconds(2))
        #expect(rig.sent.isEmpty)
        #expect(rig.virtual.imageWrites.isEmpty)

        await rig.stroke(Self.rows(4))
        await rig.advance(.seconds(1))
        #expect(rig.sent == [try Self.image(Self.rows(4))])
        rig.model.close()
    }
}
#endif
