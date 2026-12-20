#if os(iOS)
import PencilKit
import SwiftUI

/// PencilKit's canvas showing the 512 × 256 pt drawing space (``ScreenDrawingCanvas``) at the view's size.
/// Drawings and tool widths are scaled between the two spaces, so stored strokes don't depend on the device.
/// A stroke or an erasure is reported once, when the finger or Pencil lifts, never during the gesture; the
/// drawing, the tool and the history belong to ``ScreenDrawingEditor``.
struct DrawingCanvasView: UIViewRepresentable {
    /// In canvas coordinates.
    let drawing: PKDrawing
    /// The tool for a display scale (view points per canvas point).
    let tool: (CGFloat) -> PKTool
    let onChange: (PKDrawing) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ScreenCanvasView {
        let canvas = ScreenCanvasView()
        // A finger draws too, not only the Apple Pencil.
        canvas.drawingPolicy = .anyInput
        // Black ink on white whatever the appearance: PencilKit lightens black ink in the dark appearance.
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.isScrollEnabled = false
        canvas.bounces = false
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.clipsToBounds = true
        canvas.delegate = context.coordinator
        canvas.onScaleChange = { [weak coordinator = context.coordinator, weak canvas] in
            guard let coordinator, let canvas else { return }
            coordinator.sync(canvas)
        }
        context.coordinator.update(drawing: drawing, tool: tool, onChange: onChange)
        return canvas
    }

    func updateUIView(_ canvas: ScreenCanvasView, context: Context) {
        context.coordinator.update(drawing: drawing, tool: tool, onChange: onChange)
        context.coordinator.sync(canvas)
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        private var drawing = PKDrawing()
        private var tool: (CGFloat) -> PKTool = { _ in PKInkingTool(.pen) }
        private var onChange: (PKDrawing) -> Void = { _ in }
        /// The canvas-space drawing the canvas shows, and the scale it is shown at.
        private var shownDrawing: PKDrawing?
        private var shownScale: CGFloat = 0
        private var isApplyingDrawing = false
        /// The view-space drawing last assigned to the canvas: its echo isn't a change of the user's.
        private var appliedDrawing: PKDrawing?
        /// A finger or Pencil is on the canvas: a change it makes is reported when it lifts.
        private var isUsingTool = false
        private var changedWhileUsingTool = false

        func update(drawing: PKDrawing, tool: @escaping (CGFloat) -> PKTool, onChange: @escaping (PKDrawing) -> Void) {
            self.drawing = drawing
            self.tool = tool
            self.onChange = onChange
        }

        /// Shows the editor's drawing (Undo, Redo, Clear, a restored drawing, a new size) and tool at the
        /// current scale.
        func sync(_ canvas: ScreenCanvasView) {
            let scale = canvas.displayScale
            guard scale > 0 else { return }
            if shownDrawing != drawing || shownScale != scale {
                let applied = drawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
                isApplyingDrawing = true
                canvas.drawing = applied
                isApplyingDrawing = false
                appliedDrawing = applied
                shownDrawing = drawing
                shownScale = scale
            }
            canvas.tool = tool(scale)
        }

        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            isUsingTool = true
            // From here on, changes are the user's, even one back to the assigned drawing.
            appliedDrawing = nil
        }

        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            isUsingTool = false
            guard changedWhileUsingTool else { return }
            changedWhileUsingTool = false
            report(canvasView)
        }

        /// PencilKit adds a stroke when the finger or Pencil lifts; an eraser may change the drawing during
        /// its gesture. Either way the editor hears of it once, when the gesture is over.
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            // The drawing assigned by `sync` (Undo, Redo, a restored drawing, a re-created view) isn't the
            // user's change, whenever PencilKit reports it.
            guard !isApplyingDrawing, canvasView.drawing != appliedDrawing else { return }
            if isUsingTool {
                changedWhileUsingTool = true
            } else {
                report(canvasView)
            }
        }

        private func report(_ canvasView: PKCanvasView) {
            guard let canvas = canvasView as? ScreenCanvasView, canvas.displayScale > 0 else { return }
            let scale = canvas.displayScale
            let drawing = canvas.drawing.transformed(using: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
            // Already on screen: the editor's echo of this drawing needs no new assignment.
            shownDrawing = drawing
            shownScale = scale
            self.drawing = drawing
            onChange(drawing)
        }
    }
}

/// A canvas that knows its display scale: view points per canvas point.
final class ScreenCanvasView: PKCanvasView {
    private(set) var displayScale: CGFloat = 0
    var onScaleChange: (() -> Void)?

    override func layoutSubviews() {
        super.layoutSubviews()
        if contentSize != bounds.size { contentSize = bounds.size }
        let scale = bounds.width / ScreenDrawingCanvas.size.width
        guard scale > 0, scale != displayScale else { return }
        displayScale = scale
        onScaleChange?()
    }
}
#endif
