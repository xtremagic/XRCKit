#if os(iOS)
import CoreGraphics
import Foundation
import Testing
import XRCKit
@testable import XRCKitUI

/// The Playing Card example: the 52 cards of a standard deck, all drawn like the ace of spades.
@MainActor
struct PlayingCardTests {
    /// The ace of spades as sent to the remote (1024 bytes, base64), recorded before the other 51 cards were
    /// added. The index is drawn with the system font: a new iOS font could change a few pixels.
    static let aceOfSpadesBitmap = Data(base64Encoded: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAOD/////BwAAAAAAAAAAAADw/////w8AAAAAAAAAAAAA+P////8fAAAAAAAAAAAAAPj/////HwAAAAAAAAAAAAD48f///x8AAAAAAAAAAAAA+PH///8fAAAAAAAAAAAAAPj0////HwAAAAAAAAAAAAD45P///x8AAAAAAAAAAAAA+OT///8fAAAAAAAAAAAAAHjA////HwAAAAAAAAAAAAB4zv///x8AAAAAAAAAAAAAeM////8fAAAAAAAAAAAAAPj/////HwAAAAAAAAAAAAD4/////x8AAAAAAAAAAAAA+P////8fAAAAAAAAAAAAAPj7////HwAAAAAAAAAAAAD48f///x8AAAAAAAAAAAAA+OD///8fAAAAAAAAAAAAAHjAf/7/HwAAAAAAAAAAAAA4gH/+/x8AAAAAAAAAAAAAOIA//P8fAAAAAAAAAAAAAHjAH/j/HwAAAAAAAAAAAAD46g/w/x8AAAAAAAAAAAAA+PEP8P8fAAAAAAAAAAAAAPjxB+D/HwAAAAAAAAAAAAD4/wPA/x8AAAAAAAAAAAAA+P8BgP8fAAAAAAAAAAAAAPj/AAD/HwAAAAAAAAAAAAD4fwAA/h8AAAAAAAAAAAAA+D8AAPwfAAAAAAAAAAAAAPg/AAD8HwAAAAAAAAAAAAD4PwAA/B8AAAAAAAAAAAAA+D8AAPwfAAAAAAAAAAAAAPg/AAD8HwAAAAAAAAAAAAD4PwAA/B8AAAAAAAAAAAAA+H8AAI4fAAAAAAAAAAAAAPj/AACPHwAAAAAAAAAAAAD4/z/8Vx8AAAAAAAAAAAAA+P8//AMeAAAAAAAAAAAAAPj/H/gBHAAAAAAAAAAAAAD4/x/4ARwAAAAAAAAAAAAA+P8f+AMeAAAAAAAAAAAAAPj/D/AHHwAAAAAAAAAAAAD4////jx8AAAAAAAAAAAAA+P///98fAAAAAAAAAAAAAPj/////HwAAAAAAAAAAAAD4/////x8AAAAAAAAAAAAA+P////8fAAAAAAAAAAAAAPj////zHgAAAAAAAAAAAAD4////cx4AAAAAAAAAAAAA+P///wMeAAAAAAAAAAAAAPj///8nHwAAAAAAAAAAAAD4////Jx8AAAAAAAAAAAAA+P///y8fAAAAAAAAAAAAAPj///+PHwAAAAAAAAAAAAD4////jx8AAAAAAAAAAAAA+P////8fAAAAAAAAAAAAAPj/////HwAAAAAAAAAAAADw/////w8AAAAAAAAAAAAA4P////8HAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA==")!

    /// The card's lit rectangle, and the same inset by the 3-pixel border the ace keeps free of ink.
    static let card = (x: 43...84, y: 2...61)
    static let inkArea = (x: 46...81, y: 5...58)

    static func image(_ card: ScreenPlayingCard) throws -> XRCScreenImage {
        let example = ScreenImageExample.playingCard
        guard case .picture(let picture) = example.render(card: card) else {
            Issue.record("The playing card isn't drawn as a bitmap")
            throw CancellationError()
        }
        #expect(picture.width == 4 * XRCScreenImage.width && picture.height == 4 * XRCScreenImage.height)
        return try XRCScreenImageSource(picture, layout: example.layout).image(example.conversion)
    }

    /// Unlit pixels inside the card: what is drawn on it.
    static func ink(_ image: XRCScreenImage, x: ClosedRange<Int>, y: ClosedRange<Int>) -> [(x: Int, y: Int)] {
        y.flatMap { row in x.compactMap { column in image[column, row] ? nil : (column, row) } }
    }

    static func differences(_ a: XRCScreenImage, _ b: XRCScreenImage, x: ClosedRange<Int>, y: ClosedRange<Int>) -> Int {
        y.reduce(0) { count, row in count + x.filter { a[$0, row] != b[$0, row] }.count }
    }

    @Test func deckHasFiftyTwoCards() {
        let deck = ScreenPlayingCard.deck
        #expect(deck.count == 52)
        #expect(Set(deck).count == 52)
        #expect(Set(deck.map(\.name)).count == 52)
        #expect(ScreenPlayingCard.Rank.allCases.map(\.index)
                == ["A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"])
        #expect(ScreenPlayingCard.aceOfSpades.name == "Ace of Spades")
        #expect(ScreenPlayingCard(rank: .ten, suit: .hearts).name == "10 of Hearts")
    }

    /// The two "A" glyphs, drawn with the system font: the only pixels a different iOS version may move.
    static let rankGlyphs = [(x: 46...56, y: 5...14), (x: 71...81, y: 49...58)]

    /// Matches the ace captured before the 52 cards existed: every pixel outside the two rank glyphs, and
    /// all but a few inside them (the font is the system's). Identical on the iOS 27.2 simulator.
    static func matchesTheCapturedAce(_ image: XRCScreenImage) throws -> Bool {
        let reference = try XRCScreenImage(bitmap: aceOfSpadesBitmap)
        let all = differences(image, reference, x: 0...(XRCScreenImage.width - 1), y: 0...(XRCScreenImage.height - 1))
        let inGlyphs = rankGlyphs.reduce(0) { $0 + differences(image, reference, x: $1.x, y: $1.y) }
        return all == inGlyphs && inGlyphs <= 6
    }

    @Test("The ace of spades is unchanged: pixel for pixel outside the rank, which uses the system font")
    func aceOfSpadesIsUnchanged() async throws {
        #expect(Self.aceOfSpadesBitmap.count == XRCScreenImage.byteCount)
        #expect(try Self.matchesTheCapturedAce(Self.image(.aceOfSpades)))
        // The editor's initial picture is the same card.
        let editor = ScreenImageEditor()
        await editor.waitForPreparation()
        #expect(editor.card == .aceOfSpades)
        #expect(try Self.matchesTheCapturedAce(#require(editor.image)))
    }

    @Test func everyCardIsDistinctAndInTheRemoteFormat() throws {
        var bitmaps = Set<Data>()
        for card in ScreenPlayingCard.deck {
            let image = try Self.image(card)
            #expect(image.bitmap.count == XRCScreenImage.byteCount, "\(card.name)")
            #expect(try XRCScreenImage(bitmap: image.bitmap) == image, "\(card.name)")
            #expect(!image.isBlank && image != .allLit, "\(card.name)")
            bitmaps.insert(image.bitmap)
        }
        #expect(bitmaps.count == 52)
    }

    @Test("Every card keeps the ace's margins: nothing drawn outside it, a 3-pixel lit border inside it")
    func everyCardKeepsTheMargins() throws {
        let ace = try Self.image(.aceOfSpades)
        for card in ScreenPlayingCard.deck {
            let image = try Self.image(card)
            let outside = (0..<XRCScreenImage.height).flatMap { y in
                (0..<XRCScreenImage.width).filter { x in
                    !(Self.inkArea.x.contains(x) && Self.inkArea.y.contains(y)) && image[x, y] != ace[x, y]
                }
            }
            #expect(outside.isEmpty, "\(card.name): \(outside.count) pixels differ from the ace outside its ink area")
        }
    }

    @Test("The index is drawn upside down in the opposite corner, in the same place")
    func indexIsPointSymmetric() throws {
        for card in ScreenPlayingCard.deck {
            let image = try Self.image(card)
            // The rank's ink, and the same area of the picture turned half a turn. Text isn't rasterized
            // identically upside down (the ace's A neither), so the boxes may differ by one pixel.
            let top = Self.box(Self.ink(image, x: 43...62, y: 2...15))
            let bottom = Self.box(Self.ink(image.rotatedHalfTurn, x: 43...62, y: 2...15))
            for (a, b) in zip(top, bottom) { #expect(abs(a - b) <= 1, "\(card.name): \(top) \(bottom)") }
        }
    }

    /// minX, minY, maxX, maxY.
    static func box(_ points: [(x: Int, y: Int)]) -> [Int] {
        [points.map(\.x).min() ?? -1, points.map(\.y).min() ?? -1, points.map(\.x).max() ?? -1, points.map(\.y).max() ?? -1]
    }

    @Test("The index never reaches the large suit")
    func indexStaysClearOfTheLargeSuit() throws {
        for card in ScreenPlayingCard.deck {
            let image = try Self.image(card)
            // Rows of the top index: ink only on the left, at least 3 pixels from the large suit's box.
            #expect(Self.ink(image, x: 60...81, y: 5...17).isEmpty, "\(card.name)")
            // The large suit starts below the rank.
            let rank = Self.ink(image, x: 46...59, y: 5...15)
            let suit = Self.ink(image, x: 56...75, y: 16...45)
            #expect(!rank.isEmpty && !suit.isEmpty, "\(card.name)")
            #expect((rank.map(\.y).max() ?? 0) + 3 <= (suit.map(\.y).min() ?? 0), "\(card.name)")
        }
    }

    @Test("10 fits: two glyphs, the ace's left margin, clear of the large suit")
    func tenFits() throws {
        let ace = Self.ink(try Self.image(.aceOfSpades), x: 46...61, y: 5...15)
        for suit in XRCCardSuit.allCases {
            let ten = Self.ink(try Self.image(ScreenPlayingCard(rank: .ten, suit: suit)), x: 46...61, y: 5...15)
            let columns = Set(ten.map(\.x))
            let left = try #require(columns.min()), right = try #require(columns.max())
            // The ace's left edge, give or take the pixel the 1's flag rounds to; never in the card's border.
            #expect(abs(left - ace.map(\.x).min()!) <= 1 && left >= Self.inkArea.x.lowerBound)
            #expect(right <= 59)
            #expect(right - left + 1 > (ace.map(\.x).max()! - ace.map(\.x).min()! + 1), "wider than A")
            // A lit column between the 1 and the 0.
            #expect((left...right).contains { !columns.contains($0) }, "\(suit): the two digits touch")
            // Its height matches the other digits'.
            let nine = Self.ink(try Self.image(ScreenPlayingCard(rank: .nine, suit: suit)), x: 46...61, y: 5...15)
            let tenRows = ten.map(\.y), nineRows = nine.map(\.y)
            #expect(abs(tenRows.min()! - nineRows.min()!) <= 1 && abs(tenRows.max()! - nineRows.max()!) <= 1)
        }
    }

    @Test("The four suits are told apart, in the middle and in the corners", arguments: ScreenPlayingCard.Rank.allCases)
    func suitsAreDistinct(_ rank: ScreenPlayingCard.Rank) throws {
        let images = try XRCCardSuit.allCases.map { try Self.image(ScreenPlayingCard(rank: rank, suit: $0)) }
        for first in images.indices {
            for second in images.indices where second > first {
                #expect(Self.differences(images[first], images[second], x: 53...75, y: 18...45) >= 40)
                #expect(Self.differences(images[first], images[second], x: 46...55, y: 16...27) >= 6)
            }
        }
        // Each card's large suit is drawn the same whatever the rank.
        let aces = try XRCCardSuit.allCases.map { try Self.image(ScreenPlayingCard(rank: .ace, suit: $0)) }
        for (image, ace) in zip(images, aces) {
            #expect(Self.differences(image, ace, x: 62...72, y: 18...45) == 0)
        }
    }

    @Test func choosingACardRedrawsAndKeepsTheSettings() async throws {
        let editor = ScreenImageEditor()
        await editor.waitForPreparation()
        editor.isInverted = true
        let card = ScreenPlayingCard(rank: .ten, suit: .hearts)
        editor.card = card
        #expect(!editor.isReadyToSend)
        await editor.waitForPreparation()
        #expect(editor.isInverted)
        #expect(editor.accessibilityName == "10 of Hearts")
        #expect(try #require(editor.image) == (try Self.image(card)).inverted())
        // Another example, then the playing card again: the card is kept.
        editor.choose(.digit)
        await editor.waitForPreparation()
        #expect(editor.accessibilityName == "Digit")
        editor.choose(.playingCard)
        await editor.waitForPreparation()
        #expect(editor.card == card)
        #expect(editor.title == "Playing Card")
        #expect(try #require(editor.image) == (try Self.image(card)))
    }

    @Test func cardChangedOnAnotherExampleDoesNothingUntilChosen() async throws {
        let editor = ScreenImageEditor()
        editor.choose(.checkerboard)
        await editor.waitForPreparation()
        let checkerboard = try #require(editor.image)
        editor.card = ScreenPlayingCard(rank: .king, suit: .clubs)
        #expect(editor.isReadyToSend)
        #expect(editor.image == checkerboard)
    }
}

private extension XRCScreenImage {
    var rotatedHalfTurn: XRCScreenImage {
        XRCScreenImage { x, y in self[XRCScreenImage.width - 1 - x, XRCScreenImage.height - 1 - y] }
    }
}
#endif
