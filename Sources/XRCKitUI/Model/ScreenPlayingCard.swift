#if os(iOS)
import XRCKit

/// A card of a standard 52-card deck, for the Playing Card example.
struct ScreenPlayingCard: Hashable, Sendable {
    enum Rank: Int, CaseIterable, Identifiable, Sendable {
        case ace = 1, two, three, four, five, six, seven, eight, nine, ten, jack, queen, king

        var id: Self { self }

        /// The index printed in the card's corners.
        var index: String {
            switch self {
            case .ace: "A"
            case .jack: "J"
            case .queen: "Q"
            case .king: "K"
            default: String(rawValue)
            }
        }

        var name: String {
            switch self {
            case .ace: "Ace"
            case .jack: "Jack"
            case .queen: "Queen"
            case .king: "King"
            default: String(rawValue)
            }
        }
    }

    var rank: Rank
    var suit: XRCCardSuit

    static let aceOfSpades = ScreenPlayingCard(rank: .ace, suit: .spades)

    /// The 52 cards, suit by suit.
    static let deck: [ScreenPlayingCard] = XRCCardSuit.allCases.flatMap { suit in
        Rank.allCases.map { ScreenPlayingCard(rank: $0, suit: suit) }
    }

    /// "Ace of Spades", "10 of Hearts".
    var name: String { "\(rank.name) of \(suit.title)" }
}

extension XRCCardSuit {
    var title: String {
        switch self {
        case .spades: "Spades"
        case .hearts: "Hearts"
        case .diamonds: "Diamonds"
        case .clubs: "Clubs"
        }
    }

    var systemImage: String {
        switch self {
        case .spades: "suit.spade.fill"
        case .hearts: "suit.heart.fill"
        case .diamonds: "suit.diamond.fill"
        case .clubs: "suit.club.fill"
        }
    }
}
#endif
