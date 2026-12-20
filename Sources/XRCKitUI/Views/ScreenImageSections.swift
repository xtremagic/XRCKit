#if os(iOS)
import PhotosUI
import SwiftUI
import XRCKit

/// Images for the remote's screen: the Image part of the Screen tab. Nothing is sent until Send Image.
struct ScreenImageSections: View {
    @Bindable var model: XRCDashboardModel
    @State private var photoItem: PhotosPickerItem?

    private var editor: ScreenImageEditor { model.screenImageEditor }
    private var remote: XRCRemote { model.remote }

    var body: some View {
        pictureSection
        previewSection
        settingsSection
        sendSection
    }

    // MARK: Picture

    private var pictureSection: some View {
        @Bindable var editor = editor
        return Section {
            Picker(selection: exampleSelection) {
                ForEach(ScreenImageExample.allCases) { example in
                    Label(example.title, systemImage: example.systemImage).tag(Optional(example))
                }
                if editor.picture == .photo {
                    Label("Photo", systemImage: "photo").tag(ScreenImageExample?.none)
                }
            } label: {
                Text("Picture")
            }
            if editor.picture == .example(.playingCard) {
                Picker("Rank", selection: $editor.card.rank) {
                    ForEach(ScreenPlayingCard.Rank.allCases) { Text($0.name).tag($0) }
                }
                Picker("Suit", selection: $editor.card.suit) {
                    ForEach(XRCCardSuit.allCases, id: \.self) { suit in
                        Label(suit.title, systemImage: suit.systemImage).tag(suit)
                    }
                }
            }
            PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                Label("Choose Photo", systemImage: "photo.on.rectangle")
            }
            if let original = editor.original {
                Image(decorative: original, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 120)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 6))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Original picture: \(editor.accessibilityName)")
            }
        } header: {
            Text("Source")
        } footer: {
            if let summary = editor.summary {
                Text(summary)
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await load(item) }
        }
    }

    private var exampleSelection: Binding<ScreenImageExample?> {
        Binding {
            if case .example(let example) = editor.picture { return example }
            return nil
        } set: { example in
            if let example { editor.choose(example) }
        }
    }

    private func load(_ item: PhotosPickerItem) async {
        // Cleared on every path, so that choosing the same photo again loads it again.
        defer { photoItem = nil }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                editor.photoFailed("The photo couldn't be loaded.")
                return
            }
            editor.choose(photo: data)
        } catch {
            editor.photoFailed("The photo couldn't be loaded: \(error.localizedDescription)")
        }
    }

    // MARK: Preview

    private var previewSection: some View {
        Section {
            ScreenImagePreview(image: editor.image, isPreparing: editor.isPreparing)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        } header: {
            Text("On the Remote")
        } footer: {
            if let problem = editor.problem {
                Text(problem).foregroundStyle(.red)
            } else if let image = editor.image {
                Text("Exactly what the remote receives: \(image.litPixelCount) of \(XRCScreenImage.pixelCount) pixels lit.")
            }
        }
    }

    // MARK: Settings

    private var settingsSection: some View {
        @Bindable var editor = editor
        return Section {
            Picker("Scaling", selection: $editor.scaling) {
                ForEach(ScreenImageEditor.Scaling.allCases) { Text($0.title).tag($0) }
            }
            VStack(alignment: .leading) {
                LabeledContent("Threshold") {
                    Text(editor.threshold, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                }
                Slider(value: $editor.threshold, in: 0...1, step: 0.01) {
                    Text("Threshold")
                } minimumValueLabel: {
                    Image(systemName: "sun.min").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "sun.max").accessibilityHidden(true)
                }
            }
            Toggle("Dithering", isOn: $editor.isDithered)
            Toggle("Invert", isOn: $editor.isInverted)
            Button("Reset Settings", systemImage: "arrow.counterclockwise") { editor.reset() }
                .disabled(!editor.isModified)
        } header: {
            Text("Settings")
        } footer: {
            Text("A higher threshold lights fewer pixels. Dithering suits photos, not drawings.")
        }
    }

    // MARK: Send

    private var sendSection: some View {
        Section {
            Button {
                Task { await model.sendImage() }
            } label: {
                Label("Send Image", systemImage: "arrow.up.forward.app")
                    .frame(maxWidth: .infinity)
            }
            .primaryAction()
            .disabled(!model.canShowImage || !editor.isReadyToSend || remote.screen.transfer != nil)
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
            } else if remote.screen.pending != nil {
                Label("Waiting for its turn", systemImage: "hourglass")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Send")
        } footer: {
            if let reason = unavailableReason {
                Text(reason)
            } else if let error = model.commandError {
                Text(error).foregroundStyle(.red)
            }
        }
    }

    private var unavailableReason: String? {
        if let operation = model.exclusiveOperation { return operation }
        guard remote.connectionState == .connected else { return "Connect the remote in the Remote tab to use its screen." }
        guard remote.screen.supportsImages else { return "This remote's firmware doesn't show images." }
        return nil
    }
}

/// The monochrome image as the remote's OLED screen would light it, at a whole number of points per pixel.
struct ScreenImagePreview: View {
    let image: XRCScreenImage?
    var isPreparing = false

    var body: some View {
        let picture = image?.makeCGImage(lit: 1, unlit: 0)
        ViewThatFits(in: .horizontal) {
            ForEach([4, 3, 2, 1], id: \.self) { scale in
                screen(picture, scale: CGFloat(scale))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("Screen preview")
        .accessibilityValue(accessibilityValue)
    }

    private func screen(_ picture: CGImage?, scale: CGFloat) -> some View {
        ZStack {
            Color.black
            if let picture {
                Image(decorative: picture, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 128 * scale, height: 64 * scale)
                    .colorMultiply(Color(red: 0.86, green: 0.93, blue: 1))
                    .shadow(color: .white.opacity(0.35), radius: scale * 0.6)
            }
            if isPreparing {
                ProgressView().tint(.white)
            }
        }
        .frame(width: 128 * scale, height: 64 * scale)
        .padding(scale * 3)
        .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: scale * 3))
        .overlay(RoundedRectangle(cornerRadius: scale * 3).strokeBorder(.gray.opacity(0.4)))
    }

    private var accessibilityValue: String {
        guard let image else { return isPreparing ? "Preparing" : "No image" }
        if image.isBlank { return "Blank" }
        return "\(image.litPixelCount) of \(XRCScreenImage.pixelCount) pixels lit"
    }
}

#Preview {
    List { ScreenImageSections(model: XRCDashboardModel()) }
}
#endif
