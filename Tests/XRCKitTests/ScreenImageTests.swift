import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
@testable import XRCKit
@testable import XRCKitTesting

/// Test pictures built byte by byte, independently of XRCKit's converter.
enum TestPicture {
    /// An 8-bit grey picture (DeviceGray, opaque).
    static func gray(_ width: Int, _ height: Int, _ level: (Int, Int) -> UInt8) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { bytes[y * width + x] = level(x, y) } }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    /// An RGBA picture with straight (not premultiplied) colours.
    static func rgba(_ width: Int, _ height: Int, _ color: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b, a) = color(x, y)
                bytes.replaceSubrange((y * width + x) * 4..<(y * width + x) * 4 + 4, with: [r, g, b, a])
            }
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    static func png(_ image: CGImage) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        _ = CGImageDestinationFinalize(destination)
        return data as Data
    }

    /// Lit pixels as a set of (x, y).
    static func litPixels(_ image: XRCScreenImage) -> Set<[Int]> {
        var lit: Set<[Int]> = []
        for y in 0..<64 { for x in 0..<128 where image[x, y] { lit.insert([x, y]) } }
        return lit
    }
}

@Suite("Screen image values")
struct ScreenImageValueTests {
    @Test("Bit layout: rows from the top, 16 bytes each, leftmost pixel in bit 0, set = lit")
    func bitLayout() throws {
        // Positions written out by hand from the firmware's format (XBM via U8g2 drawXBMP).
        var image = XRCScreenImage()
        image[0, 0] = true
        #expect([UInt8](image.bitmap)[0] == 0x01)
        image[127, 0] = true
        #expect([UInt8](image.bitmap)[15] == 0x80)
        image[0, 63] = true
        #expect([UInt8](image.bitmap)[1008] == 0x01)
        image[127, 63] = true
        #expect([UInt8](image.bitmap)[1023] == 0x80)
        image[9, 2] = true                      // row 2 starts at byte 32; pixel 9 is bit 1 of byte 33
        #expect([UInt8](image.bitmap)[33] == 0x02)
        #expect(image.litPixelCount == 5)
        var bytes = [UInt8](repeating: 0, count: 1024)
        bytes[17] = 0b1000_0001                 // row 1, pixels 8 and 15
        let decoded = try XRCScreenImage(bitmap: Data(bytes))
        #expect(TestPicture.litPixels(decoded) == [[8, 1], [15, 1]])
    }

    @Test("The firmware's own spade bitmap reads upright: tip on the top row's pixels 7 and 8, symmetric")
    func firmwareSpade() throws {
        // XRCFirmware src/screen.cpp, spade_16 (16 × 16, 2 bytes per row), drawn with the same XBM routine.
        let spade: [UInt8] = [0x80, 0x01, 0xC0, 0x03, 0xE0, 0x07, 0xF0, 0x0F, 0xF8, 0x1F, 0xFC, 0x3F, 0xFE, 0x7F,
                              0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xBE, 0x7D, 0xB8, 0x1D, 0x80, 0x01,
                              0xC0, 0x03, 0xE0, 0x07]
        var bytes = [UInt8](repeating: 0, count: 1024)
        for row in 0..<16 {
            bytes[row * 16] = spade[row * 2]
            bytes[row * 16 + 1] = spade[row * 2 + 1]
        }
        let image = try XRCScreenImage(bitmap: Data(bytes))
        #expect((0..<16).filter { image[$0, 0] } == [7, 8])
        for y in 0..<16 { for x in 0..<8 { #expect(image[x, y] == image[15 - x, y]) } }
        #expect((0..<16).allSatisfy { image[$0, 7] })   // the widest row
    }

    @Test("A bitmap is exactly 1024 bytes, never padded or cut", arguments: [0, 1, 1023, 1025, 2048])
    func bitmapLength(_ count: Int) {
        #expect(throws: XRCError.invalidArgument("a screen image bitmap holds exactly 1024 bytes, not \(count)")) {
            try XRCScreenImage(bitmap: Data(repeating: 0xAA, count: count))
        }
    }

    @Test("Round trip, blank, all lit, inversion, pixel access")
    func values() throws {
        let checker = XRCScreenImage { x, y in (x + y) % 2 == 0 }
        #expect(try XRCScreenImage(bitmap: checker.bitmap) == checker)
        #expect(checker.litPixelCount == 4096)
        #expect([UInt8](checker.bitmap)[0] == 0b0101_0101)
        #expect([UInt8](checker.bitmap)[16] == 0b1010_1010)
        #expect(checker.inverted() == XRCScreenImage { x, y in (x + y) % 2 == 1 })
        #expect(XRCScreenImage.blank.isBlank && XRCScreenImage().isBlank)
        #expect(XRCScreenImage.allLit.litPixelCount == 8192)
        #expect(XRCScreenImage.blank.inverted() == .allLit)
        var image = XRCScreenImage.blank
        image[64, 32] = true
        #expect(image[64, 32] && !image[63, 32])
        image[64, 32] = false
        #expect(image.isBlank)
    }

    @Test("The preview shows exactly the pixels that are sent")
    func previewMatchesData() throws {
        let image = XRCScreenImage { x, y in (x * 7 + y * 3) % 5 == 0 || x == 127 }
        let preview = image.makeCGImage(lit: 1, unlit: 0)
        #expect(preview.width == 128 && preview.height == 64)
        let pixels = try #require(preview.dataProvider?.data as Data?)
        for y in 0..<64 {
            for x in 0..<128 {
                #expect((pixels[y * preview.bytesPerRow + x] == 255) == image[x, y])
            }
        }
        let tinted = image.makeCGImage(lit: 0.8, unlit: 0.2)
        #expect(image.makeCGImage(lit: .nan, unlit: .infinity).width == 128)   // NaN is black, never a crash
        let tintedPixels = try #require(tinted.dataProvider?.data as Data?)
        #expect(Set(tintedPixels) == [204, 51])
    }
}

@Suite("Screen image conversion")
struct ScreenImageConversionTests {
    private func convert(_ image: CGImage, _ layout: XRCScreenImageSource.Layout = .init(),
                         _ conversion: XRCScreenImageSource.Conversion = .init()) throws -> XRCScreenImage {
        try XRCScreenImage(image, layout: layout, conversion: conversion)
    }

    @Test("Black and white pictures: nothing lit, everything lit")
    func blackAndWhite() throws {
        #expect(try convert(TestPicture.gray(300, 150) { _, _ in 0 }).isBlank)
        #expect(try convert(TestPicture.gray(300, 150) { _, _ in 255 }, .init(scaling: .stretch)) == .allLit)
        #expect(try convert(TestPicture.gray(128, 64) { _, _ in 255 }) == .allLit)
    }

    @Test("A 128 × 64 picture is copied pixel for pixel: checkerboard, lines, corner marks")
    func pixelForPixel() throws {
        let checker = TestPicture.gray(128, 64) { x, y in (x + y) % 2 == 0 ? 255 : 0 }
        let expected = XRCScreenImage { x, y in (x + y) % 2 == 0 }
        for scaling in XRCScreenImageSource.Layout.Scaling.allCases {
            #expect(try convert(checker, .init(scaling: scaling)) == expected)
        }
        let lines = TestPicture.gray(128, 64) { x, y in x == 5 || y == 60 ? 255 : 0 }
        #expect(TestPicture.litPixels(try convert(lines)).count == 64 + 128 - 1)
        #expect(try convert(lines)[5, 0] && (try convert(lines))[0, 60] && !(try convert(lines))[6, 0])
        // Marks of different sizes in each corner: 1 × 1 top-left, 2 × 1 top-right, 1 × 2 bottom-left,
        // 3 × 3 bottom-right. Any flip or rotation would move them.
        let marks = TestPicture.gray(128, 64) { x, y in
            let lit = (x == 0 && y == 0) || (x >= 126 && y == 0) || (x == 0 && y >= 62) || (x >= 125 && y >= 61)
            return lit ? 255 : 0
        }
        #expect(TestPicture.litPixels(try convert(marks)) ==
                [[0, 0], [126, 0], [127, 0], [0, 62], [0, 63],
                 [125, 61], [126, 61], [127, 61], [125, 62], [126, 62], [127, 62], [125, 63], [126, 63], [127, 63]])
    }

    @Test("Rotation by quarter turns moves the corner marks where expected")
    func rotation() throws {
        // A 64 × 128 portrait picture: one mark at its top-left pixel, two at its top-right.
        let portrait = TestPicture.gray(64, 128) { x, y in (x == 0 && y == 0) || (x >= 62 && y == 0) ? 255 : 0 }
        let clockwise = try convert(portrait, .init(scaling: .none, rotation: .clockwise))
        #expect(TestPicture.litPixels(clockwise) == [[127, 0], [127, 62], [127, 63]])
        let counter = try convert(portrait, .init(scaling: .none, rotation: .counterclockwise))
        #expect(TestPicture.litPixels(counter) == [[0, 63], [0, 0], [0, 1]])
        let landscape = TestPicture.gray(128, 64) { x, y in x == 0 && y == 0 ? 255 : 0 }
        #expect(TestPicture.litPixels(try convert(landscape, .init(rotation: .halfTurn))) == [[127, 63]])
    }

    @Test("Portrait, landscape and tiny pictures: fit, fill, stretch, none")
    func scaling() throws {
        let portrait = TestPicture.gray(100, 200) { _, _ in 255 }      // fits as 32 × 64, centered
        let fit = try convert(portrait, .init(scaling: .fit))
        #expect(fit.litPixelCount == 32 * 64)
        #expect(fit[48, 0] && fit[79, 63] && !fit[47, 10] && !fit[80, 10])
        #expect(try convert(portrait, .init(scaling: .fill)) == .allLit)
        #expect(try convert(portrait, .init(scaling: .stretch)) == .allLit)
        let landscape = TestPicture.gray(512, 64) { _, _ in 255 }      // fits as 128 × 16
        let wide = try convert(landscape)
        #expect(wide.litPixelCount == 128 * 16)
        #expect(wide[0, 24] && wide[127, 39] && !wide[0, 23] && !wide[0, 40])
        let dot = TestPicture.gray(1, 1) { _, _ in 255 }
        #expect(TestPicture.litPixels(try convert(dot, .init(scaling: .none))) == [[63, 31]])
        #expect(try convert(dot, .init(scaling: .fit)).litPixelCount == 64 * 64)
        let wider = TestPicture.gray(200, 70) { x, _ in x == 0 || x == 199 ? 255 : 0 }
        #expect(try convert(wider, .init(scaling: .none)).isBlank)    // the edge columns are cropped
    }

    @Test("Transparency: black, white, or the shape alone")
    func transparency() throws {
        let clear = TestPicture.rgba(64, 32) { _, _ in (255, 255, 255, 0) }
        #expect(try convert(clear, .init(transparency: .black)).isBlank)
        #expect(try convert(clear, .init(transparency: .white)) == .allLit)
        #expect(try convert(clear, .init(transparency: .shape)).isBlank)
        // A dark red disc on a transparent background: too dark to light as a colour, lit as a shape.
        let disc = TestPicture.rgba(64, 32) { x, y in
            let dx = x - 32, dy = y - 16
            return dx * dx + dy * dy <= 100 ? (90, 0, 0, 255) : (0, 0, 0, 0)
        }
        #expect(try convert(disc, .init(transparency: .black)).isBlank)
        let shape = try convert(disc, .init(transparency: .shape))
        #expect(shape[64, 32] && !shape[0, 0] && shape.litPixelCount > 1000)
        // With a white background, the disc is the dark part.
        let onWhite = try convert(disc, .init(transparency: .white))
        #expect(!onWhite[64, 32] && onWhite[0, 0])
        // A fitted picture's margins take the background.
        let square = TestPicture.gray(10, 10) { _, _ in 0 }
        let framed = try convert(square, .init(transparency: .white))
        #expect(framed[0, 0] && !framed[64, 32])
    }

    @Test("Inversion lights the dark areas; without dithering it equals the inverted image when no level equals the threshold")
    func inversion() throws {
        let picture = TestPicture.gray(256, 128) { x, y in UInt8((x * 3 + y * 5) % 256) }
        let normal = try convert(picture)
        let inverted = try convert(picture, .init(), .init(isInverted: true))
        // Grey levels exactly at the threshold are lit both ways; none here.
        #expect(inverted == normal.inverted())
    }

    @Test("Threshold: lit at and above it; outside 0…1 refused, never clamped")
    func threshold() throws {
        let mid = TestPicture.gray(128, 64) { _, _ in 128 }          // 128 / 255 = 0.502
        #expect(try convert(mid, .init(), .init(threshold: 0.5)) == .allLit)
        #expect(try convert(mid, .init(), .init(threshold: 0.51)).isBlank)
        #expect(try convert(mid, .init(), .init(threshold: 0)) == .allLit)
        #expect(throws: XRCError.invalidArgument("the threshold is between 0 and 1, not 1.5")) {
            try convert(mid, .init(), .init(threshold: 1.5))
        }
        #expect(throws: XRCError.self) { try convert(mid, .init(), .init(threshold: -0.1)) }
    }

    @Test("White stays lit at threshold 1 and black stays lit at threshold 0 inverted, whatever the scaling",
          arguments: [(300, 97), (77, 31), (1000, 333)])
    func extremes(size: (Int, Int)) throws {
        let white = TestPicture.gray(size.0, size.1) { _, _ in 255 }
        let black = TestPicture.gray(size.0, size.1) { _, _ in 0 }
        for scaling in [XRCScreenImageSource.Layout.Scaling.fill, .stretch] {
            #expect(try convert(white, .init(scaling: scaling), .init(threshold: 1)) == .allLit)
            #expect(try convert(black, .init(scaling: scaling), .init(threshold: 1, isInverted: true)) == .allLit)
            #expect(try convert(black, .init(scaling: scaling), .init(threshold: 0.00001)).isBlank)
        }
    }

    @Test("Dithering turns mid-grey into a pattern with about half the pixels lit, deterministically")
    func dithering() throws {
        let grey = TestPicture.gray(128, 64) { _, _ in 128 }
        for dithering in [XRCScreenImageSource.Conversion.Dithering.floydSteinberg, .atkinson] {
            let first = try convert(grey, .init(), .init(dithering: dithering))
            #expect(first == (try convert(grey, .init(), .init(dithering: dithering))))
            #expect((3900...4300).contains(first.litPixelCount))
            // A pattern, not blocks: neighbours differ often.
            #expect((0..<127).filter { first[$0, 32] != first[$0 + 1, 32] }.count > 40)
        }
        let photo = try convert(grey, .init(), .photo)
        #expect(photo == (try convert(grey, .init(), .init(dithering: .floydSteinberg))))
    }

    @Test("Thin lines vanish when averaged, and stay with keepsThinLines")
    func thinLines() throws {
        // A one-pixel white line in a picture 8 times the screen: 1/8 of a pixel's area.
        let line = TestPicture.gray(1024, 512) { _, y in y == 256 ? 255 : 0 }
        #expect(try convert(line).isBlank)
        let kept = try convert(line, .init(), .lineArt)
        #expect((0..<128).allSatisfy { kept[$0, 32] })
        #expect(kept.litPixelCount == 128)
        // Inverted: a thin dark line on white is kept as a lit line.
        let dark = TestPicture.gray(1024, 512) { x, _ in x == 512 ? 0 : 255 }
        let keptDark = try convert(dark, .init(), .init(isInverted: true, keepsThinLines: true))
        #expect((0..<64).allSatisfy { keptDark[64, $0] } && keptDark.litPixelCount == 64)
    }

    @Test("Large pictures are reduced first and still converted correctly")
    func largePicture() throws {
        // 4096 × 2048 with wide vertical stripes (64 picture pixels = 2 screen pixels each).
        let stripes = TestPicture.gray(4096, 2048) { x, _ in (x / 64) % 2 == 0 ? 255 : 0 }
        let image = try convert(stripes)
        #expect(image == XRCScreenImage { x, _ in (x / 2) % 2 == 0 })
        let source = try XRCScreenImageSource(stripes)
        #expect(source.levels.count == 8192)
    }

    @Test("Image data: PNG decoded; corrupted or empty data refused with a clear error")
    func imageData() throws {
        let checker = TestPicture.gray(128, 64) { x, y in (x / 8 + y / 8) % 2 == 0 ? 255 : 0 }
        let png = TestPicture.png(checker)
        #expect(try XRCScreenImageSource(imageData: png).image() == (try convert(checker)))
        let refused = XRCError.invalidArgument("the data isn't an image that can be decoded")
        #expect(throws: refused) { try XRCScreenImageSource(imageData: Data()) }
        #expect(throws: refused) { try XRCScreenImageSource(imageData: Data("not an image".utf8)) }
        #expect(throws: refused) { try XRCScreenImageSource(imageData: png.prefix(40)) }
        var garbage = Data(repeating: 0, count: 4096)
        for index in garbage.indices { garbage[index] = UInt8(truncatingIfNeeded: index * 31) }
        #expect(throws: refused) { try XRCScreenImageSource(imageData: garbage) }
    }

    @Test("Grey levels: 8192 values within 0…1")
    func levels() throws {
        let levels = (0..<8192).map { Float($0 % 128) / 127 }
        let source = try XRCScreenImageSource(levels: levels)
        #expect(try source.image(.init(threshold: 0.5)) == XRCScreenImage { x, _ in Float(x) / 127 >= 0.5 })
        #expect(throws: XRCError.self) { try XRCScreenImageSource(levels: [0.5]) }
        #expect(throws: XRCError.self) { try XRCScreenImageSource(levels: Array(repeating: 1.5, count: 8192)) }
    }

    @Test("The same results as RemoteControlKit's converter on the same pictures",
          arguments: [
            ("gradient-fit-none", "571fb8084c8113dbf1dd7c0aaba41a6f1c7d230a7f418e7df0c6cd2d13a5575e"),
            ("gradient-fit-fs", "29a20cda2bae2bb73bf671d68a9b9536bfa1a321165fa22882a6d5f246ef5e31"),
            ("gradient-fit-atkinson", "c260a04313cf26104ebfe67bff83d516de4b43e687b971e3632e7f497f6f3770"),
            ("gradient-stretch-fs-inverted", "b4c535a1bdae5637f30ca7412cb232e46cc9eee25afbf671fac9eb306cdfe172"),
            ("disc-fit", "e1d4d156324747293f7341559d235e7d487e4cd8e646aed7e7ade747b92d308f"),
            ("disc-fill", "a723f0f022b6b92f86cb0ba6eee523f325152571cd81eb1b3c490db0d81ef57f"),
            ("disc-stretch", "515aec7b739591b2bd6396b6d96ad6c87b57f712534053b28eea2738d8fe537f"),
            ("noise-stretch-fs", "abfb5ce992703ffd2a7532e448fb0d458d6c38d357a9e3e70c1b0a336d97819a"),
            ("noise-fit-none", "029e048bc699ea680607510368a495a93b1a9e52431bd30e39c037690a9e099b"),
          ])
    func remoteControlKitReference(_ name: String, _ hash: String) throws {
        // Hashes of RemoteControlKit 0.1.1's ScreenImageSource + ScreenImageConverter output for the same
        // pictures and settings (generated once, outside this package).
        var seed: UInt32 = 12345
        let gradient = TestPicture.gray(256, 128) { x, _ in UInt8(x) }
        let disc = TestPicture.gray(300, 300) { x, y in
            let dx = x - 150, dy = y - 150
            return dx * dx + dy * dy <= 120 * 120 ? 255 : 0
        }
        let noise = TestPicture.gray(97, 61) { _, _ in
            seed = seed &* 1664525 &+ 1013904223
            return UInt8(seed >> 24)
        }
        let cases: [String: (CGImage, XRCScreenImageSource.Layout.Scaling, XRCScreenImageSource.Conversion)] = [
            "gradient-fit-none": (gradient, .fit, .init()),
            "gradient-fit-fs": (gradient, .fit, .init(dithering: .floydSteinberg)),
            "gradient-fit-atkinson": (gradient, .fit, .init(dithering: .atkinson)),
            "gradient-stretch-fs-inverted": (gradient, .stretch, .init(threshold: 0.4, dithering: .floydSteinberg, isInverted: true)),
            "disc-fit": (disc, .fit, .init()),
            "disc-fill": (disc, .fill, .init()),
            "disc-stretch": (disc, .stretch, .init(threshold: 0.3)),
            "noise-stretch-fs": (noise, .stretch, .init(dithering: .floydSteinberg)),
            "noise-fit-none": (noise, .fit, .init(threshold: 0.6)),
        ]
        let (picture, scaling, conversion) = try #require(cases[name])
        let bitmap = try convert(picture, .init(scaling: scaling), conversion).bitmap
        #expect(SHA256.hash(data: bitmap).map { String(format: "%02x", $0) }.joined() == hash)
    }

    @Test("Converting away from the main actor gives the same pixels")
    func asynchronous() async throws {
        let picture = TestPicture.gray(300, 200) { x, y in UInt8((x + y) % 256) }
        let synchronous = try XRCScreenImage(picture, conversion: .photo)
        let converted = try await XRCScreenImage.converting(picture, conversion: .photo)
        #expect(converted == synchronous)
        let source = try await XRCScreenImageSource.preparing(imageData: TestPicture.png(picture))
        #expect(try source.image(.photo) == synchronous)
        #expect(source.makeCGImage().width == 128)
    }
}
