#if os(iOS)
import CoreGraphics
import Foundation
import ImageIO
import Observation
import UIKit
import XRCKit

/// The Screen tab's image: a picture (an example or a photo), its settings, and the monochrome image the
/// remote would receive. Pictures are prepared away from the main actor; settings that don't change the
/// placement are applied at once. Nothing is sent from here, nothing is saved, and a photo stays in memory.
@MainActor
@Observable
final class ScreenImageEditor {
    enum Picture: Hashable {
        case example(ScreenImageExample)
        case photo
    }

    enum Scaling: String, CaseIterable, Identifiable {
        case fit, fill, stretch, none
        var id: Self { self }
        var title: String {
            switch self {
            case .fit: "Fit"
            case .fill: "Fill"
            case .stretch: "Stretch"
            case .none: "Original Size"
            }
        }
        var value: XRCScreenImageSource.Layout.Scaling {
            switch self {
            case .fit: .fit
            case .fill: .fill
            case .stretch: .stretch
            case .none: .none
            }
        }
        init(_ value: XRCScreenImageSource.Layout.Scaling) {
            switch value {
            case .fill: self = .fill
            case .stretch: self = .stretch
            case .none: self = .none
            default: self = .fit
            }
        }
    }

    private(set) var picture: Picture = .example(.playingCard)
    /// The card the Playing Card example shows. Changing it redraws the picture and keeps the settings.
    var card = ScreenPlayingCard.aceOfSpades {
        didSet { if card != oldValue, picture == .example(.playingCard) { draw(.playingCard) } }
    }
    /// The picture as chosen, for the "Original" preview.
    private(set) var original: CGImage?
    var scaling: Scaling = .fit {
        didSet { if scaling != oldValue, !isApplying { prepare() } }
    }
    var threshold: Double = 0.5 { didSet { convert() } }
    var isDithered = false { didSet { convert() } }
    var isInverted = false { didSet { convert() } }
    /// The picture placed on the screen; the previous one while a new one is prepared, nil if it couldn't be.
    private(set) var source: XRCScreenImageSource? { didSet { convert() } }
    /// The image to send: exactly the bits the remote would receive, converted once per change.
    private(set) var image: XRCScreenImage?
    private(set) var isPreparing = false
    /// Why the picture can't be used, in XRCKit's words.
    private(set) var problem: String?

    @ObservationIgnored private var input: ScreenImageInput?
    @ObservationIgnored private var photoTransparency: XRCScreenImageSource.Layout.Transparency = .black
    @ObservationIgnored private var preparation: Task<Void, Never>?
    @ObservationIgnored private var isApplying = false

    init() {
        choose(.playingCard)
    }

    var conversion: XRCScreenImageSource.Conversion {
        XRCScreenImageSource.Conversion(threshold: threshold, dithering: isDithered ? .floydSteinberg : .none,
                                        isInverted: isInverted)
    }

    /// Whether ``image`` shows the current picture and settings: not while a new picture is prepared.
    var isReadyToSend: Bool { image != nil && !isPreparing }

    var title: String {
        switch picture {
        case .example(let example): example.title
        case .photo: "Photo"
        }
    }

    /// What the picture shows, for VoiceOver: the card for the Playing Card example.
    var accessibilityName: String {
        picture == .example(.playingCard) ? card.name : title
    }

    var summary: String? {
        switch picture {
        case .example(let example): example.summary
        case .photo: "Your photo stays in memory. It's only sent to the remote."
        }
    }

    func choose(_ example: ScreenImageExample) {
        picture = .example(example)
        apply(layout: example.layout, conversion: example.conversion)
        draw(example)
    }

    /// Draws the example again with the current card, then prepares it with the current settings.
    private func draw(_ example: ScreenImageExample) {
        input = example.render(card: card)
        original = Self.preview(of: input)
        prepare()
    }

    /// A photo from the library: decoded and reduced away from the main actor.
    func choose(photo data: Data) {
        picture = .photo
        input = .data(data)
        apply(layout: XRCScreenImageSource.Layout(scaling: .fill), conversion: .photo)
        original = nil
        prepare()
        Task { [weak self] in
            let thumbnail = await Self.thumbnail(of: data)
            guard let self, case .data(let current) = self.input, current == data else { return }
            self.original = thumbnail
        }
    }

    /// The photo couldn't be loaded from the library.
    func photoFailed(_ description: String) {
        problem = description
    }

    /// The picture's own settings.
    func reset() {
        switch picture {
        case .example(let example): apply(layout: example.layout, conversion: example.conversion)
        case .photo: apply(layout: XRCScreenImageSource.Layout(scaling: .fill), conversion: .photo)
        }
        prepare()
    }

    /// Whether the settings differ from the picture's own.
    var isModified: Bool {
        let (layout, defaults): (XRCScreenImageSource.Layout, XRCScreenImageSource.Conversion) = switch picture {
        case .example(let example): (example.layout, example.conversion)
        case .photo: (XRCScreenImageSource.Layout(scaling: .fill), .photo)
        }
        return Scaling(layout.scaling) != scaling || defaults != conversion
    }

    /// Waits for the picture being prepared (tests).
    func waitForPreparation() async {
        await preparation?.value
    }

    private func convert() {
        image = try? source?.image(conversion)
    }

    private func apply(layout: XRCScreenImageSource.Layout, conversion: XRCScreenImageSource.Conversion) {
        photoTransparency = layout.transparency
        // The caller prepares the picture once.
        isApplying = true
        scaling = Scaling(layout.scaling)
        isApplying = false
        threshold = conversion.threshold
        isDithered = conversion.dithering != .none
        isInverted = conversion.isInverted
    }

    private func prepare() {
        preparation?.cancel()
        guard let input else {
            source = nil
            isPreparing = false
            problem = "The picture couldn't be drawn."
            return
        }
        var layout = XRCScreenImageSource.Layout(scaling: scaling.value)
        layout.transparency = transparency
        isPreparing = true
        problem = nil
        preparation = Task { [weak self] in
            let result: Result<XRCScreenImageSource, XRCError>
            do throws(XRCError) {
                switch input {
                case .picture(let image): result = .success(try await XRCScreenImageSource.preparing(image, layout: layout))
                case .image(let image): result = .success(try await XRCScreenImageSource.preparing(image, layout: layout))
                case .data(let data): result = .success(try await XRCScreenImageSource.preparing(imageData: data, layout: layout))
                }
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self else { return }
            self.isPreparing = false
            switch result {
            case .success(let source):
                self.source = source
            case .failure(let error):
                self.source = nil
                self.problem = error.readable
            }
        }
    }

    private var transparency: XRCScreenImageSource.Layout.Transparency {
        switch picture {
        case .example(let example): example.layout.transparency
        case .photo: photoTransparency
        }
    }

    private static func preview(of input: ScreenImageInput?) -> CGImage? {
        switch input {
        case .picture(let image): image
        case .image(let image): image.cgImage
        default: nil
        }
    }

    @concurrent
    private static func thumbnail(of data: Data) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 800]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

extension XRCError {
    /// The error as a sentence.
    var readable: String {
        if case .invalidArgument(let detail) = self { return detail.prefix(1).uppercased() + detail.dropFirst() + "." }
        return description
    }
}
#endif
