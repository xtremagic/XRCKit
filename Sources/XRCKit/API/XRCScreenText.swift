import Foundation

/// Text for the remote's screen, checked against what the remote can draw.
///
/// The remote draws printable ASCII characters in one bold font, starts a new line at each line break,
/// wraps long lines between words, and draws card suits as symbols:
///
/// ```swift
/// let card = try XRCScreenText("A♥")
/// let hand = try XRCScreenText("10♠ J♦\nQ♣")
/// try await remote.showText(hand)
/// ```
///
/// A text is checked when it is created, never altered: a character the remote can't draw, or a text too
/// long for it, throws ``XRCError/invalidArgument(_:)``. About two lines fit on the screen; what doesn't fit
/// isn't drawn. XRCKit doesn't know the font's metrics and can't tell whether a text fits.
///
/// For text typed by a user or taken from another source, ``init(converting:)`` replaces accented letters
/// and typographic punctuation with ASCII equivalents first, when you choose to:
///
/// ```swift
/// let name = try XRCScreenText(converting: "Élodie’s “Prédiction”")   // Elodie's "Prediction"
/// ```
public struct XRCScreenText: Hashable, Sendable, CustomStringConvertible {
    /// One part of a text.
    @nonexhaustive
    public enum Element: Hashable, Sendable {
        /// Printable ASCII characters (U+0020 to U+007E), except `{` and `}`.
        case text(String)
        /// A card suit, drawn as a symbol.
        case suit(XRCCardSuit)
        /// The start of a new line.
        case lineBreak
    }

    /// The most bytes a text can take on the remote. Each character and line break takes one byte, each
    /// suit three.
    public static let maximumByteCount = 49

    /// No text: shows nothing. `XRCScreenText(" ")` draws nothing too, but is a one-space text, not `blank`.
    public static let blank = XRCScreenText(validated: [])

    /// The parts of the text, adjacent characters merged into one ``Element/text(_:)``.
    public let elements: [Element]

    /// Creates a text from a string.
    ///
    /// The string may contain printable ASCII characters, line breaks (`\n`) and the suit symbols `♠` `♥`
    /// `♦` `♣`, with or without an emoji presentation selector.
    /// - Throws: ``XRCError/invalidArgument(_:)`` for any other character (accents, emoji, tabs, `\r`, `{`,
    ///   `}`), or if the text takes more than ``maximumByteCount`` bytes.
    public init(_ string: String) throws(XRCError) {
        var elements: [Element] = []
        for character in string {
            elements.append(try Self.element(for: character))
        }
        try self.init(checking: elements)
    }

    /// Creates a text from a string, after replacing the characters the remote can't draw with ASCII
    /// equivalents.
    ///
    /// Use it when the text comes from a user or another source and an approximation is acceptable; use
    /// ``init(_:)-(String)`` to refuse any character the remote can't draw as it is. The conversion:
    ///
    /// - removes accents and other diacritics: `é` → `e`, `Ç` → `C`, `ñ` → `n`;
    /// - spells out ligatures and letters without a decomposition: `œ` → `oe`, `æ` → `ae`, `ß` → `ss`,
    ///   `ø` → `o`, `ł` → `l`;
    /// - replaces typographic punctuation: curly quotes and apostrophes → `'` and `"`, `«` `»` → `"`,
    ///   dashes and the minus sign → `-`, `…` → `...`, non-breaking and other spaces → a space, a tab → a
    ///   space, `\r\n` and other line separators → a line break;
    /// - keeps the suits `♠` `♥` `♦` `♣`, and draws the outlined suits `♤` `♡` `♢` `♧` as the same suits.
    ///
    /// Characters with no ASCII equivalent (emoji, other scripts, symbols such as `€`, `{` and `}`) still
    /// throw. The size is checked after the conversion, which can make a text longer (`…` takes 3 bytes).
    /// The result is an approximation: the meaning of a word can change once its accents are removed.
    /// ``description`` gives the converted text, to show what the remote will draw.
    /// - Throws: ``XRCError/invalidArgument(_:)`` for a character without an equivalent, or if the converted
    ///   text takes more than ``maximumByteCount`` bytes.
    public init(converting string: String) throws(XRCError) {
        var elements: [Element] = []
        for character in string {
            elements.append(try Self.convertedElement(for: character))
        }
        try self.init(checking: elements)
    }

    /// Creates a text from its parts.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if a ``Element/text(_:)`` contains a character other than
    ///   printable ASCII or `\n`, or contains `{` or `}`, or if the text takes more than
    ///   ``maximumByteCount`` bytes.
    public init(_ elements: [Element]) throws(XRCError) {
        var checked: [Element] = []
        for element in elements {
            guard case .text(let string) = element else {
                checked.append(element)
                continue
            }
            for character in string {
                let parsed = try Self.element(for: character)
                guard case .suit = parsed else {
                    checked.append(parsed)
                    continue
                }
                throw .invalidArgument("use .suit for card suits in a .text element (got \"\(character)\")")
            }
        }
        try self.init(checking: checked)
    }

    private init(checking elements: [Element]) throws(XRCError) {
        let text = XRCScreenText(validated: elements)
        guard text.byteCount <= Self.maximumByteCount else {
            throw .invalidArgument("the text takes \(text.byteCount) bytes; the remote accepts \(Self.maximumByteCount), a suit counting 3")
        }
        self = text
    }

    private init(validated elements: [Element]) {
        var merged: [Element] = []
        for element in elements {
            if case .text(let added) = element, case .text(let previous)? = merged.last {
                merged[merged.count - 1] = .text(previous + added)
            } else if case .text(let added) = element, added.isEmpty {
                continue
            } else {
                merged.append(element)
            }
        }
        self.elements = merged
    }

    /// The bytes the text takes on the remote: 0 for a blank text.
    public var byteCount: Int { isBlank ? 0 : encoded.count }

    /// True for a text that shows nothing.
    public var isBlank: Bool { elements.isEmpty }

    /// The text with suit symbols and line breaks, for previews and logs: `A♥ 7♣`.
    public var description: String {
        elements.map { element in
            switch element {
            case .text(let string): string
            case .suit(let suit): String(suit.symbol)
            case .lineBreak: "\n"
            }
        }.joined()
    }

    /// What the remote receives: ASCII, `{S}` `{H}` `{D}` `{C}` for suits. A blank text is one space, which
    /// draws nothing (an empty write isn't sent).
    var encoded: Data {
        guard !isBlank else { return ScreenTextCodec.blank }
        var bytes: [UInt8] = []
        for element in elements {
            switch element {
            case .text(let string): bytes += Array(string.utf8)
            case .suit(let suit): bytes += Array("{\(suit.letter)}".utf8)
            case .lineBreak: bytes.append(0x0A)
            }
        }
        return Data(bytes)
    }

    /// A text XRCKit composes itself (the remote's name for ``XRCRemote/identify()``): its plain encoding.
    init(plain data: Data) {
        let string = String(decoding: data, as: UTF8.self)
        self.init(validated: string == " " ? [] : [.text(string)])
    }

    private static func element(for character: Character) throws(XRCError) -> Element {
        if character == "\n" { return .lineBreak }
        let scalars = character.unicodeScalars
        if let first = scalars.first, let suit = XRCCardSuit(symbol: first),
           scalars.dropFirst().allSatisfy({ $0 == "\u{FE0E}" || $0 == "\u{FE0F}" }) {
            return .suit(suit)
        }
        guard scalars.count == 1, let scalar = scalars.first, (0x20...0x7E).contains(scalar.value),
              scalar != "{", scalar != "}" else {
            throw .invalidArgument("the remote's screen can't draw \(character.debugDescription); it draws printable ASCII except { and }, line breaks and the suits ♠ ♥ ♦ ♣")
        }
        return .text(String(character))
    }

    private static func convertedElement(for character: Character) throws(XRCError) -> Element {
        if let element = try? element(for: character) { return element }
        let scalars = character.unicodeScalars
        if let first = scalars.first, let suit = XRCCardSuit(outlinedSymbol: first),
           scalars.dropFirst().allSatisfy({ $0 == "\u{FE0E}" || $0 == "\u{FE0F}" }) {
            return .suit(suit)
        }
        if lineSeparators.contains(character) { return .lineBreak }
        if scalars.count == 1, let first = scalars.first, let replacement = replacements[first] {
            return .text(replacement)
        }
        // Canonical decomposition, then without combining marks: é → e, Å → A, ñ → n.
        var ascii = ""
        for scalar in String(character).decomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.properties.generalCategory == .nonspacingMark { continue }
            if let replacement = replacements[scalar] {
                ascii += replacement
            } else if (0x20...0x7E).contains(scalar.value), scalar != "{", scalar != "}" {
                ascii.unicodeScalars.append(scalar)
            } else {
                ascii = ""
                break
            }
        }
        guard !ascii.isEmpty else {
            throw .invalidArgument("the remote's screen can't draw \(character.debugDescription), and XRCKit has no ASCII equivalent for it")
        }
        return .text(ascii)
    }

    private static let lineSeparators: Set<Character> = ["\r\n", "\r", "\u{2028}", "\u{2029}", "\u{85}"]

    /// Equivalents of characters that have no canonical decomposition into ASCII.
    private static let replacements: [Unicode.Scalar: String] = {
        var table: [Unicode.Scalar: String] = [
            "œ": "oe", "Œ": "OE", "æ": "ae", "Æ": "AE", "ß": "ss", "ẞ": "SS", "ø": "o", "Ø": "O",
            "đ": "d", "Đ": "D", "ð": "d", "Ð": "D", "ł": "l", "Ł": "L", "þ": "th", "Þ": "TH", "ı": "i",
            "ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl",
            "\u{2026}": "...", "\t": " ",
        ]
        for scalar in ["\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{2032}", "\u{2039}", "\u{203A}", "\u{02BC}"] as [Unicode.Scalar] {
            table[scalar] = "'"
        }
        for scalar in ["\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{2033}", "\u{00AB}", "\u{00BB}"] as [Unicode.Scalar] {
            table[scalar] = "\""
        }
        for scalar in ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}"] as [Unicode.Scalar] {
            table[scalar] = "-"
        }
        // No-break, narrow no-break, figure, thin, hair, en and em spaces, and the ideographic space.
        for scalar in ["\u{00A0}", "\u{202F}", "\u{2007}", "\u{2009}", "\u{200A}", "\u{2002}", "\u{2003}", "\u{3000}"] as [Unicode.Scalar] {
            table[scalar] = " "
        }
        return table
    }()
}

/// A card suit the remote's screen draws as a symbol.
public enum XRCCardSuit: Hashable, Sendable, CaseIterable, CustomStringConvertible {
    case spades, hearts, diamonds, clubs

    /// The suit's symbol: `♠`, `♥`, `♦` or `♣`.
    public var symbol: Character {
        switch self {
        case .spades: "♠"
        case .hearts: "♥"
        case .diamonds: "♦"
        case .clubs: "♣"
        }
    }

    public var description: String {
        switch self {
        case .spades: "spades"
        case .hearts: "hearts"
        case .diamonds: "diamonds"
        case .clubs: "clubs"
        }
    }

    /// The letter of the remote's suit token.
    var letter: Character {
        switch self {
        case .spades: "S"
        case .hearts: "H"
        case .diamonds: "D"
        case .clubs: "C"
        }
    }

    init?(symbol: Unicode.Scalar) {
        switch symbol {
        case "♠": self = .spades
        case "♥": self = .hearts
        case "♦": self = .diamonds
        case "♣": self = .clubs
        default: return nil
        }
    }

    /// The outlined suit symbols, which ``XRCScreenText/init(converting:)`` draws as suits.
    init?(outlinedSymbol symbol: Unicode.Scalar) {
        switch symbol {
        case "♤": self = .spades
        case "♡": self = .hearts
        case "♢": self = .diamonds
        case "♧": self = .clubs
        default: return nil
        }
    }
}
