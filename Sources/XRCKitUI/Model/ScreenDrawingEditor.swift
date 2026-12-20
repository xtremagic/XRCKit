#if os(iOS)
import Foundation
import Observation
import PencilKit
import XRCKit

/// The Screen tab's drawing: the editable PencilKit drawing with Undo and Redo, its tools, and the 128 × 64
/// image the remote receives, converted from it. Nothing is sent from here.
///
/// The drawing is converted away from the main actor, one conversion at a time: a change made meanwhile is
/// converted next, and the changes in between are skipped. The drawing and its settings are saved a moment
/// after each change, and at once by ``flush()``.
@MainActor
@Observable
final class ScreenDrawingEditor {
    enum Tool: String, CaseIterable, Identifiable {
        case pen, eraser
        var id: Self { self }
        var title: String {
            switch self {
            case .pen: "Pen"
            case .eraser: "Eraser"
            }
        }
        var systemImage: String {
            switch self {
            case .pen: "pencil.tip"
            case .eraser: "eraser"
            }
        }
    }

    private(set) var history = DrawingHistory(PKDrawing())
    var tool = Tool.pen
    /// In screen pixels, one of ``ScreenDrawingCanvas/lineWidths``.
    var lineWidth = ScreenDrawingCanvas.defaultLineWidth {
        didSet { if lineWidth != oldValue { scheduleSave() } }
    }
    /// Lights the background and leaves the ink unlit.
    var isInverted = false {
        didSet {
            guard isInverted != oldValue else { return }
            publish()
            scheduleSave()
        }
    }
    /// What the preview shows and what is sent: exactly the remote's 128 × 64 pixels.
    private(set) var image = XRCScreenImage.blank
    /// A change is being converted: ``image`` shows the previous one.
    private(set) var isConverting = false
    /// Why the drawing couldn't be converted, if it couldn't.
    private(set) var conversionProblem: String?
    /// What happened to the saved drawing, when it matters: a file set aside or a save that failed.
    private(set) var storageNote: String?
    /// Set by the Screen tab: the drawing is shown (Drawing chosen and the tab on screen).
    var isShown = false {
        didSet { if isShown != oldValue { onShownChange?() } }
    }

    /// Called with ``image`` once the drawing left by a finished stroke (pen or eraser), Undo or Redo is
    /// converted: once per edit, the newest when edits come faster than conversions. Never during a gesture,
    /// and never for Clear Drawing, Invert, the tool or width, or the drawing restored at launch. Auto Send.
    @ObservationIgnored var onEdit: (@MainActor (XRCScreenImage) -> Void)?
    /// Called after each change of ``isShown``.
    @ObservationIgnored var onShownChange: (@MainActor () -> Void)?

    @ObservationIgnored private let store: ScreenDrawingStore?
    @ObservationIgnored private let saveDelay: Duration
    /// Saving is off when a file that couldn't be read is still in the way.
    @ObservationIgnored private var canSave = true
    /// The file holds a drawing in format 2: it is copied aside before it is first saved over.
    @ObservationIgnored private var mustPreserveCanvasFile = false
    @ObservationIgnored private var needsSave = false
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    /// The drawing converted, before ``isInverted`` applies.
    @ObservationIgnored private var inkImage = XRCScreenImage.blank
    @ObservationIgnored private var conversion: Task<Void, Never>?
    /// Counts the drawing's changes, so that a conversion knows whether its result is still the latest.
    @ObservationIgnored private var revision = 0
    /// The revision made by the last stroke, Undo or Redo, until its image is passed to ``onEdit``; `nil`
    /// once passed on, or when a later change (Clear Drawing) isn't one.
    @ObservationIgnored private var editRevision: Int?

    /// Restores the drawing `store` holds, if any; `nil` keeps nothing (tests, previews).
    init(store: ScreenDrawingStore?, saveDelay: Duration = .seconds(1)) {
        self.store = store
        self.saveDelay = saveDelay
        switch store?.load() {
        case .drawing(let drawing, let snapshot):
            restore(drawing, snapshot)
        case .convertedFromCanvas(let drawing, let snapshot):
            restore(drawing, snapshot)
            mustPreserveCanvasFile = true
        case .setAside(let destination, let reason):
            storageNote = "The saved drawing couldn't be used (\(reason)). It was kept as \(destination.lastPathComponent)."
        case .unreadable(let reason):
            canSave = false
            storageNote = reason + " It is kept, and nothing is saved until the next launch."
        case .nothing, nil:
            break
        }
        // Restoring isn't a change to save.
        pendingSave?.cancel()
        pendingSave = nil
        needsSave = false
        convert()
    }

    /// Takes a saved drawing and its settings, at launch.
    private func restore(_ drawing: PKDrawing, _ snapshot: ScreenDrawingStore.Snapshot) {
        history = DrawingHistory(drawing)
        if ScreenDrawingCanvas.lineWidths.contains(snapshot.lineWidth) {
            lineWidth = snapshot.lineWidth
        }
        isInverted = snapshot.isInverted
    }

    var drawing: PKDrawing { history.current }
    var isEmpty: Bool { drawing.strokes.isEmpty }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }

    /// The PencilKit tool for a canvas shown at `scale` view points per canvas point.
    func canvasTool(scale: CGFloat) -> PKTool {
        switch tool {
        case .eraser:
            PKEraserTool(.fixedWidthBitmap, width: ScreenDrawingCanvas.eraserWidth(lineWidth: lineWidth) * scale)
        case .pen:
            PKInkingTool(.pen, color: .black, width: ScreenDrawingCanvas.penWidth(pixels: lineWidth) * scale)
        }
    }

    /// Records a drawing made on the canvas, in canvas coordinates: once per finished stroke or erasure, when
    /// the finger or Pencil lifts (``DrawingCanvasView``). Passed to ``onEdit`` once converted.
    func drawingChanged(_ drawing: PKDrawing) {
        if history.commit(drawing) { drawingDidChange(isEdit: true) }
    }

    func undo() {
        if history.undo() { drawingDidChange(isEdit: true) }
    }

    func redo() {
        if history.redo() { drawingDidChange(isEdit: true) }
    }

    /// Clear Drawing: erases the drawing here, undoably. Nothing is passed to ``onEdit``: the remote's screen
    /// is left as it is.
    func clear() {
        if history.commit(PKDrawing()) { drawingDidChange(isEdit: false) }
    }

    /// Writes a change not yet saved now (the app goes to the background or the dashboard closes).
    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard needsSave, canSave, let store else { return }
        if mustPreserveCanvasFile {
            do {
                try store.preserveCanvasFile()
                mustPreserveCanvasFile = false
            } catch {
                storageNote = "The drawing couldn't be saved: the drawing saved earlier couldn't be copied aside "
                    + "(\(error.localizedDescription)). It is kept as it is."
                return
            }
        }
        needsSave = false
        let snapshot = ScreenDrawingStore.Snapshot(drawingData: drawing.dataRepresentation(),
                                                   lineWidth: lineWidth, isInverted: isInverted)
        do {
            try store.save(snapshot)
            if storageNote?.hasPrefix("The drawing couldn't be saved") == true { storageNote = nil }
        } catch {
            storageNote = "The drawing couldn't be saved: \(error.localizedDescription)"
        }
    }

    /// Waits until ``image`` shows the current drawing (tests).
    func waitForConversion() async {
        while let conversion {
            await conversion.value
        }
    }

    // MARK: Private

    private func drawingDidChange(isEdit: Bool) {
        revision += 1
        editRevision = isEdit ? revision : nil
        scheduleSave()
        convert()
    }

    private func scheduleSave() {
        needsSave = true
        guard store != nil, canSave else { return }
        pendingSave?.cancel()
        let delay = saveDelay
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Converts the current drawing, unless a conversion is running: that one converts again when it ends.
    private func convert() {
        guard conversion == nil else { return }
        let drawing = drawing
        guard !drawing.strokes.isEmpty else {
            isConverting = false
            conversionProblem = nil
            inkImage = .blank
            publish()
            passOnEdit()
            return
        }
        let revision = revision
        isConverting = true
        conversion = Task { [weak self] in
            let result: Result<XRCScreenImage, XRCError>
            do throws(XRCError) {
                result = .success(try await ScreenDrawingRasterizer.inkImage(of: drawing))
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.conversion = nil
            guard revision == self.revision else {
                self.convert()
                return
            }
            self.isConverting = false
            switch result {
            case .success(let image):
                self.conversionProblem = nil
                self.inkImage = image
                self.publish()
                self.passOnEdit()
            case .failure(let error):
                self.conversionProblem = error.readable
                self.editRevision = nil
            }
        }
    }

    private func publish() {
        let image = isInverted ? inkImage.inverted() : inkImage
        guard image != self.image else { return }
        self.image = image
    }

    /// Passes ``image`` to ``onEdit`` if it shows the drawing left by a stroke, Undo or Redo not yet passed on.
    private func passOnEdit() {
        guard editRevision == revision else { return }
        editRevision = nil
        onEdit?(image)
    }
}
#endif
