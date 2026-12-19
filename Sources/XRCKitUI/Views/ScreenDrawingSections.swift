#if os(iOS)
import SwiftUI
import XRCKit

/// Drawings for the remote's screen: the Drawing part of the Screen tab. The drawing is kept between
/// launches; nothing is sent until Send Drawing, or after each stroke while Auto Send is on.
struct ScreenDrawingSections: View {
    @Bindable var model: XRCDashboardModel

    private var editor: ScreenDrawingEditor { model.screenDrawing }
    private var remote: XRCRemote { model.remote }

    var body: some View {
        drawingSection
        previewSection
        sendSection
        autoSendSection
    }

    // MARK: Drawing

    private var drawingSection: some View {
        @Bindable var editor = editor
        return Section {
            DrawingCanvasView(drawing: editor.drawing,
                              tool: { [editor] scale in editor.canvasTool(scale: scale) },
                              onChange: { [editor] drawing in editor.drawingChanged(drawing) })
                .aspectRatio(ScreenDrawingCanvas.aspectRatio, contentMode: .fit)
                // At most the canvas's own size: tool widths stay within PencilKit's ranges.
                .frame(maxWidth: ScreenDrawingCanvas.size.width)
                .overlay {
                    Rectangle().strokeBorder(Color(.separator)).allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Drawing canvas")
                .accessibilityHint("Draw with a finger or Apple Pencil. The remote's screen is 128 by 64 pixels.")
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))

            HStack(spacing: 16) {
                Picker("Tool", selection: $editor.tool) {
                    ForEach(ScreenDrawingEditor.Tool.allCases) { tool in
                        Text(tool.title).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                Button("Undo", systemImage: "arrow.uturn.backward") { editor.undo() }
                    .disabled(!editor.canUndo)
                Button("Redo", systemImage: "arrow.uturn.forward") { editor.redo() }
                    .disabled(!editor.canRedo)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)

            Picker("Line Width", selection: $editor.lineWidth) {
                ForEach(ScreenDrawingCanvas.lineWidths, id: \.self) { width in
                    Text(width == 1 ? "1 pixel" : "\(width) pixels").tag(width)
                }
            }

            Button("Clear Drawing", systemImage: "trash", role: .destructive) { editor.clear() }
                .disabled(editor.isEmpty)
        } header: {
            Text("Drawing")
        } footer: {
            if let note = editor.storageNote {
                Text(note)
            } else {
                Text("Clear Drawing erases the drawing here only, and can be undone.")
            }
        }
    }

    // MARK: Preview

    private var previewSection: some View {
        @Bindable var editor = editor
        return Section {
            ScreenImagePreview(image: editor.image)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            Toggle("Invert", isOn: $editor.isInverted)
        } header: {
            Text("On the Remote")
        } footer: {
            if let problem = editor.conversionProblem {
                Text(problem).foregroundStyle(.red)
            } else {
                Text("Exactly what the remote receives: \(editor.image.litPixelCount) of \(XRCScreenImage.pixelCount) pixels lit.")
            }
        }
    }

    // MARK: Send

    private var sendSection: some View {
        Section {
            Button {
                Task { await model.sendDrawing() }
            } label: {
                Label("Send Drawing", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .primaryAction()
            .disabled(!model.canShowImage || remote.screen.transfer != nil)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowSeparator(.hidden)

            Button {
                Task { await model.clearScreen() }
            } label: {
                Label("Clear Screen", systemImage: "rectangle")
                    .frame(maxWidth: .infinity)
            }
            .secondaryAction()
            .disabled(!model.canShowText)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowSeparator(.hidden)

            if let transfer = remote.screen.transfer {
                ProgressView(value: transfer.progress) {
                    Text("Sending")
                } currentValueLabel: {
                    Text("\(transfer.acknowledgedByteCount) of \(XRCScreenImage.byteCount) bytes acknowledged")
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Send")
        } footer: {
            if let reason = unavailableReason {
                Text(reason)
            } else if let error = model.commandError {
                Text(error).foregroundStyle(.red)
            } else {
                Text("Clear Screen clears the remote's screen; the drawing stays here.")
            }
        }
    }

    // MARK: Auto Send

    private var autoSendSection: some View {
        @Bindable var autoSend = model.autoSend
        return Section {
            Toggle("Auto Send", isOn: $autoSend.isOn)
        } footer: {
            Text("Automatically sends your drawing after each stroke.")
        }
    }

    private var unavailableReason: String? {
        if let operation = model.exclusiveOperation { return operation }
        guard remote.connectionState == .connected else { return "Connect the remote in the Remote tab to use its screen." }
        guard remote.screen.supportsImages else { return "This remote's firmware doesn't show images." }
        return nil
    }
}

#Preview {
    List { ScreenDrawingSections(model: XRCDashboardModel()) }
}
#endif
