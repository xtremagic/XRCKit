#if os(iOS)
import CoreGraphics
import Foundation
import ImageIO
import PencilKit
import Testing
import UIKit
import UniformTypeIdentifiers
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

// MARK: Helpers

/// A straight pen stroke from `from` to `to`, in canvas points (4 pt per screen pixel).
private func line(_ from: CGPoint, _ to: CGPoint, pixels: Int = 1) -> PKStroke {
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

private func drawing(_ strokes: PKStroke...) -> PKDrawing {
    PKDrawing(strokes: strokes)
}

/// A line across the whole screen on row 10 (canvas y 40…44), and a vertical one on column 127.
private let row10 = line(CGPoint(x: -20, y: 42), CGPoint(x: 532, y: 42))
private let column127 = line(CGPoint(x: 510, y: -20), CGPoint(x: 510, y: 276))

private func image(_ drawing: PKDrawing) throws -> XRCScreenImage {
    try ScreenDrawingRasterizer.inkImageNow(of: drawing)
}

/// A folder of its own for one test, removed at the end.
private final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appending(path: "ScreenDrawingTests-\(UUID().uuidString)")
    var store: ScreenDrawingStore { ScreenDrawingStore(url: url.appending(path: "ScreenDrawing.json")) }
    var contents: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []).sorted()
    }
    deinit { try? FileManager.default.removeItem(at: url) }
}

// MARK: Canvas and conversion

struct ScreenDrawingCanvasTests {
    @Test("The canvas has the screen's 2:1 shape, 4 points per pixel both ways")
    func canvasProportions() {
        #expect(ScreenDrawingCanvas.size == CGSize(width: 512, height: 256))
        #expect(ScreenDrawingCanvas.aspectRatio == 2)
        #expect(ScreenDrawingCanvas.size.width / CGFloat(XRCScreenImage.width)
                == ScreenDrawingCanvas.size.height / CGFloat(XRCScreenImage.height))
    }

    @Test("Tool widths stay within PencilKit's valid ranges, from the narrowest iPhone to full size",
          arguments: ScreenDrawingCanvas.lineWidths)
    func toolWidthsAreValid(pixels: Int) {
        for scale: CGFloat in [288.0 / 512, 343.0 / 512, 1] {
            #expect(PKInkingTool.InkType.pen.validWidthRange.contains(ScreenDrawingCanvas.penWidth(pixels: pixels) * scale))
            #expect(PKEraserTool.EraserType.fixedWidthBitmap.validWidthRange
                .contains(ScreenDrawingCanvas.eraserWidth(lineWidth: pixels) * scale))
        }
    }

    @Test("A drawing scales exactly between the view and the canvas")
    func drawingsScaleBetweenViewAndCanvas() throws {
        let original = drawing(line(CGPoint(x: 40, y: 40), CGPoint(x: 200, y: 120), pixels: 2))
        let scale: CGFloat = 358 / 512
        let shown = original.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
        let point = try #require(original.strokes.first?.path.first?.location)
        let shownStroke = try #require(shown.strokes.first)
        let shownPoint = try #require(shownStroke.path.first?.location).applying(shownStroke.transform)
        #expect(abs(shownPoint.x - point.x * scale) < 0.001 && abs(shownPoint.y - point.y * scale) < 0.001)
        let back = shown.transformed(using: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
        #expect(try image(back) == image(original))
    }
}

struct ScreenDrawingRasterizerTests {
    @Test("An empty drawing is a blank screen of 1024 bytes")
    func emptyIsBlank() throws {
        let blank = try image(PKDrawing())
        #expect(blank.isBlank)
        #expect(blank.bitmap.count == XRCScreenImage.byteCount)
    }

    @Test("The drawing is rendered at the canvas's size, 16 samples per screen pixel")
    func grayRenderingSize() throws {
        let gray = try #require(ScreenDrawingRasterizer.grayImage(of: drawing(row10)))
        #expect(gray.width == 512 && gray.height == 256)
    }

    @Test("A 1-pixel horizontal line lights its row and nothing far from it")
    func horizontalLine() throws {
        let result = try image(drawing(row10))
        #expect((0..<128).allSatisfy { result[$0, 10] })
        #expect((0..<64).filter { $0 < 9 || $0 > 11 }.allSatisfy { y in (0..<128).allSatisfy { !result[$0, y] } })
    }

    @Test("Pixels keep their orientation, down to the bytes sent")
    func orientation() throws {
        let result = try image(drawing(column127, line(CGPoint(x: 2, y: 2), CGPoint(x: 14, y: 2))))
        #expect((0..<64).allSatisfy { result[127, $0] })
        #expect(result[1, 0] && result[2, 0])
        #expect(!result[0, 63] && !result[64, 32])
        // Column 127 is bit 7 of each row's last byte.
        let bytes = [UInt8](result.bitmap)
        #expect((0..<64).allSatisfy { bytes[$0 * 16 + 15] & 0x80 != 0 })
    }

    @Test("A thin diagonal stays continuous")
    func thinDiagonal() throws {
        let result = try image(drawing(line(CGPoint(x: 0, y: 0), CGPoint(x: 512, y: 256))))
        for x in 0..<128 {
            let y = x / 2
            #expect((max(y - 1, 0)...min(y + 1, 63)).contains { result[x, $0] }, "column \(x)")
        }
    }

    @Test("An erased part goes dark; the rest of the stroke is unchanged")
    func erasure() throws {
        // PencilKit's bitmap eraser leaves the stroke with a mask: the part still shown.
        var masked = row10
        let before = try image(drawing(row10))
        masked.mask = UIBezierPath(rect: CGRect(x: 0, y: 0, width: 256, height: 256))
        let after = try image(drawing(masked))
        #expect((0..<60).allSatisfy { after[$0, 10] == before[$0, 10] })
        #expect((68..<128).allSatisfy { !after[$0, 10] })
    }

    @Test("Converted away from the main actor: the same image")
    func offMainActor() async throws {
        let sample = drawing(row10, column127)
        #expect(try await ScreenDrawingRasterizer.inkImage(of: sample) == image(sample))
    }
}

// MARK: History

struct DrawingHistoryTests {
    @Test func undoRedo() {
        var history = DrawingHistory(0)
        #expect(!history.canUndo && !history.canRedo)
        let committed = [history.commit(1), history.commit(2), history.commit(2)]
        #expect(committed == [true, true, false])
        let undone = history.undo()
        #expect(undone && history.current == 1)
        #expect(history.canRedo)
        let redone = history.redo()
        #expect(redone && history.current == 2)
        let redoneAgain = history.redo()
        #expect(!redoneAgain)
        history.undo()
        history.commit(5)
        #expect(!history.canRedo)
        #expect(history.current == 5)
    }

    @Test("Undo keeps the last steps only")
    func limit() {
        var history = DrawingHistory(0, limit: 3)
        for value in 1...10 { history.commit(value) }
        var undone = 0
        while history.undo() { undone += 1 }
        #expect(undone == 3)
        #expect(history.current == 7)
    }
}

// MARK: Editor

@MainActor
struct ScreenDrawingEditorTests {
    @Test("A new editor holds an empty drawing and a blank image")
    func creation() async {
        let editor = ScreenDrawingEditor(store: nil)
        await editor.waitForConversion()
        #expect(editor.isEmpty)
        #expect(editor.image.isBlank)
        #expect(!editor.canUndo && !editor.canRedo)
        #expect(editor.tool == .pen)
        #expect(editor.lineWidth == ScreenDrawingCanvas.defaultLineWidth)
        #expect(!editor.isInverted)
        #expect(!editor.isShown)
    }

    @Test("A stroke is converted, and the image passed on once")
    func strokeConverted() async throws {
        let editor = ScreenDrawingEditor(store: nil)
        var received: [XRCScreenImage] = []
        editor.onEdit = { received.append($0) }
        let lines = drawing(row10)
        editor.drawingChanged(lines)
        await editor.waitForConversion()
        #expect(editor.image == (try image(lines)))
        #expect(received == [editor.image])
        #expect(editor.canUndo)
        // The same drawing again (the canvas echoing it) is no new step.
        editor.drawingChanged(lines)
        await editor.waitForConversion()
        #expect(received.count == 1)
        editor.undo()
        #expect(!editor.canUndo)
        #expect(editor.isEmpty)
    }

    @Test("Changes made during a conversion: the newest is converted, the ones between are skipped")
    func newestWins() async throws {
        let editor = ScreenDrawingEditor(store: nil)
        var received: [XRCScreenImage] = []
        editor.onEdit = { received.append($0) }
        editor.drawingChanged(drawing(row10))
        editor.drawingChanged(drawing(row10, column127))
        editor.drawingChanged(drawing(column127))
        await editor.waitForConversion()
        #expect(editor.image == (try image(drawing(column127))))
        #expect(received == [editor.image])
    }

    @Test("Shown and hidden: the hook is called on each change only")
    func shownHook() {
        let editor = ScreenDrawingEditor(store: nil)
        var calls = 0
        editor.onShownChange = { calls += 1 }
        editor.isShown = true
        editor.isShown = true
        editor.isShown = false
        #expect(calls == 2)
    }

    @Test("The eraser is PencilKit's bitmap eraser, wider than the line")
    func eraserTool() throws {
        let editor = ScreenDrawingEditor(store: nil)
        editor.tool = .eraser
        let eraser = try #require(editor.canvasTool(scale: 1) as? PKEraserTool)
        #expect(eraser.eraserType == .fixedWidthBitmap)
        #expect(eraser.width > ScreenDrawingCanvas.penWidth(pixels: editor.lineWidth))
        editor.tool = .pen
        let pen = try #require(editor.canvasTool(scale: 0.5) as? PKInkingTool)
        #expect(pen.width == ScreenDrawingCanvas.penWidth(pixels: editor.lineWidth) * 0.5)
    }

    @Test("Erasing part of a stroke updates the image")
    func erasing() async throws {
        let editor = ScreenDrawingEditor(store: nil)
        editor.drawingChanged(drawing(row10))
        var masked = row10
        masked.mask = UIBezierPath(rect: CGRect(x: 0, y: 0, width: 256, height: 256))
        editor.drawingChanged(drawing(masked))
        await editor.waitForConversion()
        #expect(editor.image[20, 10])
        #expect(!editor.image[100, 10])
    }

    @Test("Undo and Redo restore the drawing and its image")
    func undoRedo() async throws {
        let editor = ScreenDrawingEditor(store: nil)
        let first = drawing(row10)
        editor.drawingChanged(first)
        editor.drawingChanged(drawing(row10, column127))
        await editor.waitForConversion()
        let both = editor.image
        editor.undo()
        await editor.waitForConversion()
        #expect(editor.drawing == first)
        #expect(editor.image == (try image(drawing(row10))))
        #expect(editor.canRedo)
        editor.redo()
        await editor.waitForConversion()
        #expect(editor.image == both)
        #expect(!editor.canRedo)
    }

    @Test("Clear Drawing empties the drawing at once, and can be undone")
    func clear() async throws {
        let editor = ScreenDrawingEditor(store: nil)
        editor.drawingChanged(drawing(row10))
        await editor.waitForConversion()
        editor.clear()
        #expect(editor.isEmpty)
        #expect(editor.image.isBlank)
        editor.undo()
        await editor.waitForConversion()
        #expect(editor.image == (try image(drawing(row10))))
    }

    @Test("Invert lights the background at once, and isn't an edit")
    func invert() async throws {
        let editor = ScreenDrawingEditor(store: nil)
        editor.drawingChanged(drawing(row10))
        await editor.waitForConversion()
        let normal = editor.image
        var received: [XRCScreenImage] = []
        editor.onEdit = { received.append($0) }
        editor.isInverted = true
        #expect(editor.image == normal.inverted())
        // Not an edit for Auto Send: only strokes, Undo and Redo are.
        #expect(received.isEmpty)
        editor.clear()
        #expect(editor.image == .allLit)
    }
}

// MARK: Persistence

@MainActor
struct ScreenDrawingStoreTests {
    @Test("A snapshot is saved and read back unchanged")
    func roundTrip() throws {
        let folder = TemporaryFolder()
        let snapshot = ScreenDrawingStore.Snapshot(drawingData: drawing(row10).dataRepresentation(),
                                                   lineWidth: 3, isInverted: true)
        try folder.store.save(snapshot)
        guard case .drawing(let restored, let loaded) = folder.store.load() else {
            Issue.record("not loaded")
            return
        }
        #expect(loaded == snapshot)
        #expect(try image(restored) == image(drawing(row10)))
    }

    @Test("No file: nothing to restore, nothing written")
    func noFile() {
        let folder = TemporaryFolder()
        guard case .nothing = folder.store.load() else {
            Issue.record("expected nothing")
            return
        }
        ScreenDrawingEditor(store: folder.store).flush()
        #expect(folder.contents.isEmpty)
    }

    @Test("Saved a moment after a change, not at once; flush() writes at once")
    func deferredSave() async throws {
        let folder = TemporaryFolder()
        let editor = ScreenDrawingEditor(store: folder.store, saveDelay: .seconds(60))
        editor.drawingChanged(drawing(row10))
        editor.lineWidth = 4
        #expect(folder.contents.isEmpty)
        editor.flush()
        #expect(folder.contents == ["ScreenDrawing.json"])

        let quick = ScreenDrawingEditor(store: folder.store, saveDelay: .milliseconds(20))
        quick.isInverted = true
        try await Task.sleep(for: .milliseconds(500))
        guard case .drawing(_, let snapshot) = folder.store.load() else {
            Issue.record("not saved")
            return
        }
        #expect(snapshot.isInverted)
        #expect(snapshot.lineWidth == 4)
    }

    @Test("The drawing and its settings come back after a restart")
    func restoreAfterRestart() async throws {
        let folder = TemporaryFolder()
        do {
            let editor = ScreenDrawingEditor(store: folder.store)
            editor.drawingChanged(drawing(row10, column127))
            editor.lineWidth = 6
            editor.isInverted = true
            editor.flush()
        }
        let restarted = ScreenDrawingEditor(store: folder.store)
        await restarted.waitForConversion()
        #expect(restarted.drawing.strokes.count == 2)
        #expect(restarted.lineWidth == 6)
        #expect(restarted.isInverted)
        #expect(restarted.image == (try image(drawing(row10, column127))).inverted())
        #expect(!restarted.canUndo)
        #expect(restarted.storageNote == nil)
    }

    @Test("A file written in the historical format loads")
    func historicalFormat() async throws {
        let folder = TemporaryFolder()
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let data = drawing(row10).dataRepresentation().base64EncodedString()
        // As JSONEncoder writes it by default: the drawing's data in Base64, keys in any order.
        let json = #"{"isInverted":false,"lineWidth":4,"drawingData":"\#(data)"}"#
        try Data(json.utf8).write(to: folder.store.url)
        let editor = ScreenDrawingEditor(store: folder.store)
        await editor.waitForConversion()
        #expect(editor.drawing.strokes.count == 1)
        #expect(editor.lineWidth == 4)
        #expect(editor.image == (try image(drawing(row10))))
    }

    @Test("A line width the app doesn't offer falls back to the default")
    func unknownLineWidth() throws {
        let folder = TemporaryFolder()
        try folder.store.save(.init(drawingData: PKDrawing().dataRepresentation(), lineWidth: 5, isInverted: false))
        #expect(ScreenDrawingEditor(store: folder.store).lineWidth == ScreenDrawingCanvas.defaultLineWidth)
    }

    @Test("A file that isn't a drawing is kept aside, never overwritten", arguments: [
        #"{"something":"else"}"#,
        #"{"isInverted":false,"lineWidth":2,"drawingData":"bm90IGEgZHJhd2luZw=="}"#,
    ])
    func unrecognizedFileSetAside(content: String) async throws {
        let folder = TemporaryFolder()
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: folder.store.url)
        let editor = ScreenDrawingEditor(store: folder.store)
        #expect(editor.isEmpty)
        #expect(editor.storageNote != nil)
        let kept = try #require(folder.contents.first { $0.hasPrefix("ScreenDrawing.unreadable-") })
        #expect(try String(contentsOf: folder.url.appending(path: kept), encoding: .utf8) == content)
        // A new drawing is saved under the usual name; the kept file is untouched.
        editor.drawingChanged(drawing(row10))
        editor.flush()
        #expect(folder.contents.count == 2)
        #expect(try String(contentsOf: folder.url.appending(path: kept), encoding: .utf8) == content)
        guard case .drawing(let saved, _) = folder.store.load() else {
            Issue.record("not saved")
            return
        }
        #expect(try image(saved) == image(drawing(row10)))
    }

    @Test("A file that can't be read is left in place and nothing is saved over it")
    func unreadableFileLeftAlone() throws {
        let folder = TemporaryFolder()
        // A folder where the file should be: it exists, and can't be read as data.
        let marker = folder.store.url.appending(path: "keep")
        try FileManager.default.createDirectory(at: folder.store.url, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: marker)
        let editor = ScreenDrawingEditor(store: folder.store)
        #expect(editor.storageNote != nil)
        editor.drawingChanged(drawing(row10))
        editor.flush()
        #expect(FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
        #expect(folder.contents == ["ScreenDrawing.json"])
    }
}

// MARK: Drawings in file format 2

/// A file in format 2, written as development builds wrote them (JSONEncoder's defaults: the background's
/// PNG in Base64, no `background` key without one). Synthetic: built here, never read from a device.
struct CanvasFile: Encodable {
    struct Stroke: Encodable {
        var tool: String
        var width: Double
        var points: [Double]
    }

    var format = 2
    var background: Data?
    var strokes: [Stroke]
    var lineWidth = 2
    var isInverted = false

    var data: Data { get throws { try JSONEncoder().encode(self) } }

    var decoded: LegacyCanvasDrawing.File {
        get throws { try JSONDecoder().decode(LegacyCanvasDrawing.File.self, from: data) }
    }
}

private func pen(_ points: [CGPoint], pixels: Int) -> CanvasFile.Stroke {
    CanvasFile.Stroke(tool: "pen", width: Double(ScreenDrawingCanvas.penWidth(pixels: pixels)),
                      points: points.flatMap { [Double($0.x), Double($0.y)] })
}

private func eraser(_ points: [CGPoint], lineWidth: Int) -> CanvasFile.Stroke {
    CanvasFile.Stroke(tool: "eraser", width: Double(ScreenDrawingCanvas.eraserWidth(lineWidth: lineWidth)),
                      points: points.flatMap { [Double($0.x), Double($0.y)] })
}

/// Points along `curve` for `t` in 0…1, as a finger draws them (quantized to 1/8 point, like the canvas).
private func path(_ count: Int, _ curve: (CGFloat) -> CGPoint) -> [CGPoint] {
    (0...count).map { index in
        let point = curve(CGFloat(index) / CGFloat(count))
        return CGPoint(x: (point.x * 8).rounded() / 8, y: (point.y * 8).rounded() / 8)
    }
}

/// A 512 × 256 grey PNG, first row at the top, as the canvas saved its background.
private func backgroundPNG(_ level: (Int, Int) -> UInt8) throws -> Data {
    let width = 512, height = 256
    var pixels = [UInt8](repeating: 255, count: width * height)
    for y in 0..<height { for x in 0..<width { pixels[y * width + x] = level(x, y) } }
    let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
    let picture = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                       bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                       provider: provider, decode: nil, shouldInterpolate: true,
                                       intent: .defaultIntent))
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, picture, nil)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

/// A reproducible generator for random scribbles.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// The pixels where two images differ.
private func differences(_ a: XRCScreenImage, _ b: XRCScreenImage) -> [String] {
    var result: [String] = []
    for y in 0..<XRCScreenImage.height {
        for x in 0..<XRCScreenImage.width where a[x, y] != b[x, y] {
            result.append("(\(x), \(y)) \(a[x, y] ? "lit" : "unlit") instead of \(b[x, y] ? "lit" : "unlit")")
        }
    }
    return result
}

private func litCount(_ image: XRCScreenImage) -> Int {
    (0..<XRCScreenImage.height).reduce(0) { sum, y in
        sum + (0..<XRCScreenImage.width).filter { image[$0, y] }.count
    }
}

/// The synthetic drawings the conversion is checked on.
enum CanvasSample: String, CaseIterable, CustomTestStringConvertible {
    case curves, erasedStrokes, background, backgroundAtTheThreshold, thinLines, dots, checkerboard
    case width1, width2, width3, width4, width6
    case random1, random2, random3, random4, random5
    case blank, eraserOnly, fullScreen

    var testDescription: String { rawValue }

    var isBlank: Bool { self == .blank || self == .eraserOnly }

    func file() throws -> CanvasFile {
        switch self {
        case .curves:
            return CanvasFile(strokes: [
                pen(path(160) { CGPoint(x: $0 * 512, y: 128 + 90 * sin($0 * 4 * .pi)) }, pixels: 2),
                pen(path(120) { CGPoint(x: 256 + 100 * cos($0 * 2 * .pi), y: 128 + 100 * sin($0 * 2 * .pi)) }, pixels: 3),
                pen(path(300) { t in
                    let angle = t * 8 * .pi, radius = 6 + t * 110
                    return CGPoint(x: 256 + radius * cos(angle), y: 128 + radius * sin(angle))
                }, pixels: 1),
            ])
        case .erasedStrokes:
            return CanvasFile(strokes: [
                pen([CGPoint(x: -20, y: 60), CGPoint(x: 530, y: 60)], pixels: 4),
                pen(path(80) { CGPoint(x: 20 + $0 * 470, y: 200 - 150 * $0 * $0) }, pixels: 2),
                eraser([CGPoint(x: 128, y: 0), CGPoint(x: 140, y: 256)], lineWidth: 4),
                eraser([CGPoint(x: 300.375, y: 61.5)], lineWidth: 2),
                eraser(path(40) { CGPoint(x: 380 + 60 * $0, y: 40 + 160 * $0) }, lineWidth: 1),
                pen([CGPoint(x: 130, y: 100), CGPoint(x: 130, y: 180)], pixels: 1),
            ], lineWidth: 4)
        case .background:
            let png = try backgroundPNG { x, y in
                if y < 64 { return UInt8(x / 2) }                                      // a grey ramp
                if hypot(Double(x - 120), Double(y - 160)) < 60 { return 0 }           // a black disc
                if y == 230 || x == 400 || (x - y) == 200 { return 0 }                 // 1-point lines
                return 255
            }
            return CanvasFile(background: png, strokes: [
                pen(path(60) { CGPoint(x: 250 + 200 * $0, y: 100 + 40 * sin($0 * 6)) }, pixels: 3),
                eraser([CGPoint(x: 120, y: 120), CGPoint(x: 120, y: 200)], lineWidth: 2),
                eraser([CGPoint(x: 0, y: 30), CGPoint(x: 512, y: 34)], lineWidth: 1),
            ])
        case .backgroundAtTheThreshold:
            // Levels around 0.75 of white: ink coverage around the canvas's quarter.
            return CanvasFile(background: try backgroundPNG { x, y in UInt8(180 + (x / 4 + y / 4) % 24) }, strokes: [])
        case .thinLines:
            return CanvasFile(strokes: [
                pen([CGPoint(x: 0, y: 40), CGPoint(x: 512, y: 40)], pixels: 1),        // on a row boundary
                pen([CGPoint(x: 0, y: 82), CGPoint(x: 512, y: 82)], pixels: 1),        // on a row centre
                pen([CGPoint(x: 3, y: 121.3), CGPoint(x: 509, y: 121.3)], pixels: 1),
                pen([CGPoint(x: 0, y: 0), CGPoint(x: 512, y: 256)], pixels: 1),
                pen([CGPoint(x: 0, y: 256), CGPoint(x: 512, y: 0)], pixels: 1),
                pen([CGPoint(x: 510, y: -20), CGPoint(x: 510, y: 276)], pixels: 1),
                pen([CGPoint(x: 1, y: 10), CGPoint(x: 1, y: 250)], pixels: 1),
                pen([CGPoint(x: 100, y: 200), CGPoint(x: 101, y: 200)], pixels: 1),
            ], lineWidth: 1)
        case .dots:
            var strokes: [CanvasFile.Stroke] = []
            for (index, pixels) in ScreenDrawingCanvas.lineWidths.enumerated() {
                for step in 0..<12 {
                    let x = 20 + CGFloat(step) * 40 + CGFloat(step) * 0.375
                    let y = 24 + CGFloat(index) * 48 + CGFloat(step % 4) * 0.875
                    strokes.append(pen([CGPoint(x: x, y: y)], pixels: pixels))
                }
            }
            return CanvasFile(strokes: strokes)
        case .checkerboard:
            // Every other screen pixel: 4096 runs of one pixel.
            return CanvasFile(background: try backgroundPNG { x, y in (x / 4 + y / 4).isMultiple(of: 2) ? 0 : 255 },
                              strokes: [])
        case .width1, .width2, .width3, .width4, .width6:
            let pixels = switch self {
            case .width1: 1
            case .width2: 2
            case .width3: 3
            case .width4: 4
            default: 6
            }
            return CanvasFile(strokes: [
                pen(path(100) { CGPoint(x: 10 + $0 * 490, y: 30 + 200 * $0 * (1 - $0) * 4 * 0.9) }, pixels: pixels),
                pen([CGPoint(x: 37.5, y: 200), CGPoint(x: 37.5, y: 200)], pixels: pixels),
                pen([CGPoint(x: 60, y: 240), CGPoint(x: 260, y: 236), CGPoint(x: 270, y: 150)], pixels: pixels),
                eraser([CGPoint(x: 256, y: 0), CGPoint(x: 250, y: 256)], lineWidth: pixels),
            ], lineWidth: pixels)
        case .random1, .random2, .random3, .random4, .random5:
            var generator = SplitMix64(state: UInt64(rawValue.last!.wholeNumberValue!) * 7919)
            var strokes: [CanvasFile.Stroke] = []
            for _ in 0..<40 {
                let pixels = ScreenDrawingCanvas.lineWidths.randomElement(using: &generator)!
                var point = CGPoint(x: .random(in: -20...532, using: &generator), y: .random(in: -20...276, using: &generator))
                var points = [point]
                for _ in 0..<Int.random(in: 0...60, using: &generator) {
                    point.x += .random(in: -12...12, using: &generator)
                    point.y += .random(in: -12...12, using: &generator)
                    points.append(CGPoint(x: (point.x * 8).rounded() / 8, y: (point.y * 8).rounded() / 8))
                }
                strokes.append(Bool.random(using: &generator) || strokes.isEmpty
                    ? pen(points, pixels: pixels) : eraser(points, lineWidth: pixels))
            }
            return CanvasFile(strokes: strokes, lineWidth: 3, isInverted: true)
        case .blank:
            return CanvasFile(strokes: [])
        case .eraserOnly:
            return CanvasFile(strokes: [eraser([CGPoint(x: 10, y: 10), CGPoint(x: 400, y: 200)], lineWidth: 6)])
        case .fullScreen:
            return CanvasFile(strokes: [pen([CGPoint(x: -300, y: 128), CGPoint(x: 812, y: 128)], pixels: 150)],
                              lineWidth: 6)
        }
    }
}

struct LegacyCanvasDrawingTests {
    @Test("The canvas's rendering: a 1-pixel line lights its row, the eraser cuts it, a background shows")
    func legacyRendering() throws {
        let row = CanvasFile(strokes: [pen([CGPoint(x: -20, y: 42), CGPoint(x: 532, y: 42)], pixels: 1)])
        let lit = try LegacyCanvasDrawing.inkImage(of: row.decoded)
        #expect((0..<128).allSatisfy { lit[$0, 10] })
        #expect(litCount(lit) == 128)

        var erased = row
        erased.strokes.append(eraser([CGPoint(x: 256, y: 0), CGPoint(x: 256, y: 256)], lineWidth: 1))
        let cut = try LegacyCanvasDrawing.inkImage(of: erased.decoded)
        #expect(!cut[64, 10] && cut[0, 10] && cut[127, 10])
        #expect(litCount(cut) < 128)

        let background = CanvasFile(background: try backgroundPNG { x, _ in x < 256 ? 0 : 255 }, strokes: [])
        let half = try LegacyCanvasDrawing.inkImage(of: background.decoded)
        #expect((0..<64).allSatisfy { y in half[0, y] && half[63, y] && !half[64, y] && !half[127, y] })
    }

    @Test("Each sample converts to PencilKit strokes that light exactly the same pixels",
          arguments: CanvasSample.allCases)
    func conversionIsExact(sample: CanvasSample) throws {
        let legacy = try LegacyCanvasDrawing.inkImage(of: sample.file().decoded)
        #expect(legacy.isBlank == sample.isBlank)
        if sample == .fullScreen { #expect(legacy == .allLit) }
        let converted = LegacyCanvasDrawing.drawing(lighting: legacy)
        #expect(converted.strokes.allSatisfy { $0.ink.inkType == .monoline })
        let rendered = try image(converted)
        let wrong = differences(rendered, legacy)
        #expect(wrong.isEmpty, "\(wrong.count) pixels differ: \(wrong.prefix(12))")

        // Saved and read back as PencilKit's data: the same pixels.
        let reread = try PKDrawing(data: converted.dataRepresentation())
        #expect(try image(reread) == legacy)
        // Shown on a smaller or larger canvas view and back.
        for scale: CGFloat in [288.0 / 512, 358.0 / 512, 2, 3] {
            let back = converted.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(using: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            #expect(try image(back) == legacy, "scale \(scale)")
        }
    }

    @Test("One stroke per run of lit pixels, one pixel wide, its caps within the run")
    func runs() throws {
        let image = XRCScreenImage { x, y in (y == 3 && (10...14).contains(x)) || (y == 3 && x == 20) || (y == 63 && x >= 120) }
        let drawing = LegacyCanvasDrawing.drawing(lighting: image)
        #expect(drawing.strokes.count == 3)
        let first = try #require(drawing.strokes.first)
        let locations = first.path.map(\.location)
        #expect(locations.first == CGPoint(x: 42, y: 14) && locations.last == CGPoint(x: 58, y: 14))
        #expect(first.path.allSatisfy { $0.size == CGSize(width: 4, height: 4) })
        #expect(drawing.strokes[1].path.map(\.location) == [CGPoint(x: 81.5, y: 14), CGPoint(x: 82.5, y: 14)])
        #expect(LegacyCanvasDrawing.drawing(lighting: .blank).strokes.isEmpty)
        #expect(LegacyCanvasDrawing.drawing(lighting: .allLit).strokes.count == 64)
    }

    @Test("The declared format tells the two file formats apart")
    func formats() throws {
        #expect(LegacyCanvasDrawing.declaredFormat(of: try CanvasFile(strokes: []).data) == 2)
        let pencilKit = #"{"isInverted":false,"lineWidth":4,"drawingData":""}"#
        #expect(LegacyCanvasDrawing.declaredFormat(of: Data(pencilKit.utf8)) == nil)
        #expect(LegacyCanvasDrawing.declaredFormat(of: Data("not json".utf8)) == nil)
    }
}

@MainActor
struct ScreenDrawingMigrationTests {
    private func write(_ file: CanvasFile, in folder: TemporaryFolder) throws -> Data {
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        let data = try file.data
        try data.write(to: folder.store.url)
        return data
    }

    private func bytes(_ name: String, in folder: TemporaryFolder) throws -> Data {
        try Data(contentsOf: folder.url.appending(path: name))
    }

    /// A PencilKit file left by an earlier version, beside the drawing: synthetic.
    private func writePencilKitCopy(in folder: TemporaryFolder) throws -> Data {
        let json = #"{"isInverted":true,"lineWidth":6,"drawingData":"\#(drawing(row10).dataRepresentation().base64EncodedString())"}"#
        let data = Data(json.utf8)
        try data.write(to: folder.url.appending(path: "ScreenDrawing.pencilkit.json"))
        return data
    }

    @Test("A format-2 drawing loads as PencilKit strokes, settings kept, and the same screen image",
          arguments: [CanvasSample.erasedStrokes, .background, .random2, .width1])
    func loadsConverted(sample: CanvasSample) async throws {
        let folder = TemporaryFolder()
        for isInverted in [false, true] {
            var file = try sample.file()
            file.isInverted = isInverted
            let original = try write(file, in: folder)
            let legacy = try LegacyCanvasDrawing.inkImage(of: file.decoded)
            let editor = ScreenDrawingEditor(store: folder.store, saveDelay: .milliseconds(10))
            await editor.waitForConversion()
            #expect(!editor.isEmpty)
            #expect(editor.lineWidth == file.lineWidth)
            #expect(editor.isInverted == isInverted)
            #expect(editor.image == (isInverted ? legacy.inverted() : legacy))
            #expect(!editor.canUndo)
            #expect(editor.storageNote == nil)
            // Loading writes nothing, even after the save delay.
            try await Task.sleep(for: .milliseconds(200))
            #expect(folder.contents == ["ScreenDrawing.json"])
            #expect(try bytes("ScreenDrawing.json", in: folder) == original)
        }
    }

    @Test("The canvas file is copied aside once before the first save; the PencilKit copy is never touched")
    func migrationKeepsEveryFile() async throws {
        let folder = TemporaryFolder()
        let original = try write(try CanvasSample.erasedStrokes.file(), in: folder)
        let pencilKit = try writePencilKitCopy(in: folder)
        let legacy = try LegacyCanvasDrawing.inkImage(of: CanvasSample.erasedStrokes.file().decoded)

        let editor = ScreenDrawingEditor(store: folder.store)
        await editor.waitForConversion()
        // Erasing part of the converted drawing works like on any drawing.
        var strokes = editor.drawing.strokes
        strokes[0].mask = UIBezierPath(rect: CGRect(x: 0, y: 0, width: 256, height: 256))
        editor.drawingChanged(PKDrawing(strokes: strokes))
        editor.flush()
        #expect(folder.contents == ["ScreenDrawing.canvas.json", "ScreenDrawing.json", "ScreenDrawing.pencilkit.json"])
        #expect(try bytes("ScreenDrawing.canvas.json", in: folder) == original)
        #expect(try bytes("ScreenDrawing.pencilkit.json", in: folder) == pencilKit)
        guard case .drawing(let saved, let snapshot) = folder.store.load() else {
            Issue.record("not saved in PencilKit's format")
            return
        }
        #expect(snapshot.lineWidth == 4)
        #expect(try image(saved) == image(editor.drawing))
        #expect(try image(saved) != legacy)

        // Undo goes back to the drawing as loaded; saved again, nothing more is copied.
        editor.undo()
        await editor.waitForConversion()
        #expect(editor.image == legacy)
        editor.flush()
        #expect(folder.contents.count == 3)
        #expect(try bytes("ScreenDrawing.canvas.json", in: folder) == original)

        // A second launch reads PencilKit's format: nothing to convert, nothing copied.
        let relaunched = ScreenDrawingEditor(store: folder.store)
        await relaunched.waitForConversion()
        #expect(relaunched.image == legacy)
        relaunched.lineWidth = 6
        relaunched.flush()
        #expect(folder.contents.count == 3)
        #expect(try bytes("ScreenDrawing.pencilkit.json", in: folder) == pencilKit)
    }

    @Test("Load, save, load: the same drawing and image; the conversion is the same each time")
    func idempotent() async throws {
        let folder = TemporaryFolder()
        let file = try CanvasSample.random4.file()
        _ = try write(file, in: folder)
        guard case .convertedFromCanvas(let first, let snapshot) = folder.store.load(),
              case .convertedFromCanvas(let second, _) = folder.store.load() else {
            Issue.record("not converted")
            return
        }
        // PencilKit's data isn't byte-stable between encodings; the strokes are the same.
        #expect(first.strokes.map { $0.path.map(\.location) } == second.strokes.map { $0.path.map(\.location) })
        #expect(snapshot.isInverted && snapshot.lineWidth == 3)
        try folder.store.preserveCanvasFile()
        try folder.store.save(snapshot)
        guard case .drawing(let reloaded, let resaved) = folder.store.load() else {
            Issue.record("not reloaded")
            return
        }
        #expect(resaved == snapshot)
        #expect(try image(reloaded) == LegacyCanvasDrawing.inkImage(of: file.decoded))
    }

    @Test("A different file already named like the copy is kept: the copy takes the next free name")
    func existingCopyKept() throws {
        let folder = TemporaryFolder()
        let original = try write(try CanvasSample.dots.file(), in: folder)
        let other = Data("an earlier copy".utf8)
        try other.write(to: folder.url.appending(path: "ScreenDrawing.canvas.json"))
        let copy = try folder.store.preserveCanvasFile()
        #expect(copy?.lastPathComponent == "ScreenDrawing.canvas-2.json")
        #expect(try bytes("ScreenDrawing.canvas.json", in: folder) == other)
        #expect(try bytes("ScreenDrawing.canvas-2.json", in: folder) == original)
        // Again: the identical copy is found, nothing is added.
        #expect(try folder.store.preserveCanvasFile()?.lastPathComponent == "ScreenDrawing.canvas-2.json")
        #expect(folder.contents.count == 3)
    }

    @Test("If the canvas file can't be copied aside, it isn't saved over")
    func copyFailurePreventsSaving() async throws {
        let folder = TemporaryFolder()
        let original = try write(try CanvasSample.curves.file(), in: folder)
        let editor = ScreenDrawingEditor(store: folder.store)
        await editor.waitForConversion()
        let path = folder.url.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        editor.lineWidth = 6
        editor.flush()
        #expect(editor.storageNote?.contains("couldn't be copied aside") == true)
        #expect(folder.contents == ["ScreenDrawing.json"])
        #expect(try bytes("ScreenDrawing.json", in: folder) == original)
        // Once the folder can be written again, the next save copies first.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        editor.flush()
        #expect(folder.contents == ["ScreenDrawing.canvas.json", "ScreenDrawing.json"])
        #expect(try bytes("ScreenDrawing.canvas.json", in: folder) == original)
    }

    @Test("A canvas file in an unknown format or damaged is set aside, unchanged", arguments: [
        #"{"format":3,"strokes":[],"lineWidth":2,"isInverted":false}"#,
        #"{"format":2,"strokes":[{"tool":"pen","width":8,"points":[1]}],"lineWidth":2,"isInverted":false}"#,
        #"{"format":2,"strokes":[{"tool":"brush","width":8,"points":[1,2]}],"lineWidth":2,"isInverted":false}"#,
        #"{"format":2,"background":"bm90IGEgcGljdHVyZQ==","strokes":[],"lineWidth":2,"isInverted":false}"#,
        #"{"format":2,"strokes":[{"tool":"pen","width":8,"points":[1,2]}],"lineWidth":2"#,
    ])
    func damagedCanvasFileSetAside(content: String) throws {
        let folder = TemporaryFolder()
        try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: folder.store.url)
        let editor = ScreenDrawingEditor(store: folder.store)
        #expect(editor.isEmpty)
        #expect(editor.storageNote != nil)
        let kept = try #require(folder.contents.first { $0.hasPrefix("ScreenDrawing.unreadable-") })
        #expect(try String(contentsOf: folder.url.appending(path: kept), encoding: .utf8) == content)
        editor.drawingChanged(drawing(row10))
        editor.flush()
        #expect(folder.contents.count == 2)
        #expect(!folder.contents.contains("ScreenDrawing.canvas.json"))
    }

    @Test("A converted drawing restored at launch isn't an edit")
    func migrationIsNoEdit() async throws {
        let folder = TemporaryFolder()
        _ = try write(try CanvasSample.curves.file(), in: folder)
        let editor = ScreenDrawingEditor(store: folder.store)
        var edits: [XRCScreenImage] = []
        editor.onEdit = { edits.append($0) }
        await editor.waitForConversion()
        #expect(!editor.image.isBlank)
        #expect(edits.isEmpty)
    }

    @Test("Loading and converting a drawing sends nothing, even with Auto Send on and the drawing shown")
    func noBluetoothWriteWhileMigrating() async throws {
        let folder = TemporaryFolder()
        let original = try write(try CanvasSample.background.file(), in: folder)
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        await simulator.settle()
        virtual.clearHistory()
        let model = XRCDashboardModel(remote: remote, isVirtual: true, drawingStore: folder.store)
        model.activity.selectedTab = .screen
        model.screenDrawing.isShown = true
        model.autoSend.isOn = true
        #expect(model.autoSend.isOn)
        await model.screenDrawing.waitForConversion()
        await simulator.advance(by: .seconds(2))
        #expect(!model.screenDrawing.image.isBlank)
        #expect(virtual.imageWrites.isEmpty)
        #expect(remote.screen.lastContent == nil)
        #expect(folder.contents == ["ScreenDrawing.json"])
        #expect(try bytes("ScreenDrawing.json", in: folder) == original)

        // The first stroke is sent: the wiring is there.
        model.screenDrawing.drawingChanged(PKDrawing(strokes: model.screenDrawing.drawing.strokes + [row10]))
        await model.screenDrawing.waitForConversion()
        await simulator.advance(by: .seconds(2))
        #expect(virtual.drawnImages == [model.screenDrawing.image.bitmap])
        model.close()
    }
}
#endif
