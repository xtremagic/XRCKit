#if os(iOS)
import CoreImage
import Foundation
import ImageIO
import Testing
import XRCKit
@testable import XRCKitUI

@MainActor
struct ScreenImageEditorTests {
    @Test(arguments: ScreenImageExample.allCases)
    func everyExampleConverts(_ example: ScreenImageExample) async throws {
        let editor = ScreenImageEditor()
        editor.choose(example)
        await editor.waitForPreparation()
        #expect(editor.problem == nil)
        let image = try #require(editor.image)
        #expect(!image.isBlank)
        #expect(image != .allLit)
        #expect(editor.original != nil || example == .symbol)
        // Drawn the same way every time.
        let again = ScreenImageEditor()
        again.choose(example)
        await again.waitForPreparation()
        #expect(again.image == image)
    }

    @Test("While a new picture is prepared, the previous image can't be sent")
    func notReadyWhilePreparing() async throws {
        let editor = ScreenImageEditor()
        await editor.waitForPreparation()
        let card = try #require(editor.image)
        #expect(editor.isReadyToSend)
        editor.choose(.checkerboard)
        #expect(!editor.isReadyToSend)
        await editor.waitForPreparation()
        #expect(editor.isReadyToSend)
        #expect(try #require(editor.image) != card)
    }

    @Test func orientationExampleIsUpright() async throws {
        let editor = ScreenImageEditor()
        editor.choose(.orientation)
        await editor.waitForPreparation()
        let image = try #require(editor.image)
        // The large mark fills the top-left 6 × 6 pixels; the small one only 3 × 3 at the top right.
        #expect((0..<6).allSatisfy { x in (0..<6).allSatisfy { y in image[x, y] } })
        #expect(image[125, 2] && !image[122, 4])
        // The arrow points up, in the middle.
        #expect(image[64, 8] && !image[64, 45])
    }

    @Test func qrCodeDecodesFromThePixelsSent() async throws {
        let editor = ScreenImageEditor()
        editor.choose(.qrCode)
        await editor.waitForPreparation()
        let image = try #require(editor.image)
        // Enlarged without smoothing, as a camera would see the screen up close (not a physical test).
        let preview = CIImage(cgImage: image.makeCGImage())
            .samplingNearest()
            .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                               options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let messages = detector.features(in: preview).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        #expect(messages == ["XRCKit QR test"])
    }

    @Test func settingsChangeTheImageAndResetRestoresThem() async throws {
        let editor = ScreenImageEditor()
        editor.choose(.digit)
        await editor.waitForPreparation()
        let original = try #require(editor.image)
        #expect(!editor.isModified)
        editor.isInverted = true
        // The dark areas are lit; edge pixels exactly at the threshold are lit both ways.
        let inverted = try #require(editor.image)
        let differences = (0..<64).flatMap { y in (0..<128).filter { x in inverted[x, y] == original[x, y] } }
        #expect(differences.count < 40)
        #expect(inverted[0, 0] != original[0, 0])
        #expect(editor.isModified)
        editor.isInverted = false
        editor.threshold = 0.99
        #expect(try #require(editor.image).litPixelCount < original.litPixelCount)
        editor.scaling = .none
        await editor.waitForPreparation()
        #expect(editor.image != nil)
        editor.reset()
        await editor.waitForPreparation()
        #expect(!editor.isModified)
        #expect(editor.image == original)
    }

    @Test func photoIsPreparedWithPhotoSettings() async throws {
        let editor = ScreenImageEditor()
        editor.choose(photo: Self.gradientPNG())
        await editor.waitForPreparation()
        #expect(editor.picture == .photo)
        #expect(editor.scaling == .fill)
        #expect(editor.isDithered)
        let image = try #require(editor.image)
        #expect((3000...5200).contains(image.litPixelCount))
    }

    @Test func invalidPhotoIsReported() async {
        let editor = ScreenImageEditor()
        editor.choose(photo: Data("not an image".utf8))
        await editor.waitForPreparation()
        #expect(editor.image == nil)
        #expect(editor.problem == "The data isn't an image that can be decoded.")
    }

    /// A horizontal grey gradient, as PNG data.
    private static func gradientPNG() -> Data {
        let width = 300, height = 200
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { bytes[y * width + x] = UInt8(x * 255 / (width - 1)) } }
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
#endif
