/// An effect of the haptic chip's library.
///
/// The current XRC hardware has a Texas Instruments DRV2605L haptic driver, used with its LRA library: its
/// effects are numbered 1–123 in TI's datasheet ("Waveform Library Effects List"). These effects belong to
/// that chip: a remote with another chip may not offer them, which ``XRCFeature/hapticEffects`` tells. For
/// patterns that don't depend on the chip, use vibration steps (``XRCHapticStep``).
///
/// The constants cover the effects used most; ``all`` lists every effect XRCKit offers, and
/// ``init(number:)`` takes an effect by its number in the datasheet.
///
/// Effect 118 isn't offered: it plays until it is stopped, and the remote can't stop it (firmware 2.1.x would
/// stop handling Bluetooth and its inputs, motor on, until it loses power). XRCKit refuses it everywhere.
///
/// Most effects' lengths aren't documented: ``documentedDuration`` is `nil` for them, and a pattern that
/// holds them has an ``XRCHapticDuration/atLeast(_:)`` duration.
public struct XRCHapticEffect: Hashable, Sendable, Identifiable, CustomStringConvertible {
    /// The effect's number in the chip's library (TI DRV2605L datasheet): 1–123, never 118.
    public let number: Int

    public var id: Int { number }

    /// Creates an effect from its number in the TI DRV2605L datasheet.
    /// - Throws: ``XRCError/invalidArgument(_:)`` for a number outside 1–123, and for 118.
    public init(number: Int) throws(XRCError) {
        switch number {
        case 118:
            throw .invalidArgument("effect 118 plays until it is stopped and the remote can't stop it")
        case 1...123:
            self.number = number
        case 0:
            throw .invalidArgument("0 isn't an effect: it ends a sequence")
        case 124...127:
            throw .invalidArgument("\(number) isn't an effect of the library")
        case 128...255:
            throw .invalidArgument("\(number) is a wait, not an effect: use XRCHapticEffectStep.wait(_:)")
        default:
            throw .invalidArgument("effect numbers go from 1 to 123")
        }
    }

    private init(unchecked number: Int) {
        self.number = number
    }

    /// The effect's name in the datasheet; the percentage is its nominal strength, not a measurement.
    public var name: String { Self.names[number - 1] }

    public var description: String { "\(number) \(name)" }

    /// The family the effect belongs to.
    public var category: Category {
        switch number {
        case 1...12, 17...46: .clicks
        case 13...16, 47...51: .buzzes
        case 52...57: .pulses
        case 58...69: .transitions
        case 70...117: .ramps
        default: .hums
        }
    }

    /// The length the datasheet gives for the effect: only the 750 ms and 1000 ms alerts have one. `nil` for
    /// the others, whose length XRCKit doesn't know.
    public var documentedDuration: Duration? {
        switch number {
        case 15: .milliseconds(750)
        case 16: .milliseconds(1000)
        default: nil
        }
    }

    /// The families of the library, in the datasheet's order.
    @nonexhaustive
    public enum Category: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        /// Clicks, ticks, double and triple clicks.
        case clicks
        /// Buzzes, fuzz and the 750 ms and 1000 ms alerts.
        case buzzes
        /// Pulsing effects.
        case pulses
        /// Transition clicks and hums.
        case transitions
        /// Ramps up and down.
        case ramps
        /// Smooth hums.
        case hums

        public var description: String {
            switch self {
            case .clicks: "clicks"
            case .buzzes: "buzzes"
            case .pulses: "pulses"
            case .transitions: "transitions"
            case .ramps: "ramps"
            case .hums: "hums"
            }
        }
    }

    /// Every effect XRCKit offers, by number: 1–117 and 119–123.
    public static let all: [XRCHapticEffect] = (1...123).filter { $0 != 118 }.map(XRCHapticEffect.init(unchecked:))

    // MARK: Clicks

    /// 1 Strong Click 100%.
    public static let strongClick = XRCHapticEffect(unchecked: 1)
    /// 2 Strong Click 60%.
    public static let strongClick60 = XRCHapticEffect(unchecked: 2)
    /// 3 Strong Click 30%.
    public static let strongClick30 = XRCHapticEffect(unchecked: 3)
    /// 4 Sharp Click 100%.
    public static let sharpClick = XRCHapticEffect(unchecked: 4)
    /// 5 Sharp Click 60%.
    public static let sharpClick60 = XRCHapticEffect(unchecked: 5)
    /// 6 Sharp Click 30%.
    public static let sharpClick30 = XRCHapticEffect(unchecked: 6)
    /// 7 Soft Bump 100%.
    public static let softBump = XRCHapticEffect(unchecked: 7)
    /// 8 Soft Bump 60%.
    public static let softBump60 = XRCHapticEffect(unchecked: 8)
    /// 9 Soft Bump 30%.
    public static let softBump30 = XRCHapticEffect(unchecked: 9)
    /// 10 Double Click 100%.
    public static let doubleClick = XRCHapticEffect(unchecked: 10)
    /// 11 Double Click 60%.
    public static let doubleClick60 = XRCHapticEffect(unchecked: 11)
    /// 12 Triple Click 100%.
    public static let tripleClick = XRCHapticEffect(unchecked: 12)
    /// 24 Sharp Tick 1 100%.
    public static let sharpTick = XRCHapticEffect(unchecked: 24)
    /// 27 Short Double Click Strong 1 100%.
    public static let shortDoubleClick = XRCHapticEffect(unchecked: 27)
    /// 30 Short Double Click Strong 4 30%.
    public static let shortDoubleClick30 = XRCHapticEffect(unchecked: 30)

    // MARK: Buzzes and alerts

    /// 13 Soft Fuzz 60%.
    public static let softFuzz = XRCHapticEffect(unchecked: 13)
    /// 14 Strong Buzz 100%.
    public static let strongBuzz = XRCHapticEffect(unchecked: 14)
    /// 15 750 ms Alert 100%: the datasheet gives its length.
    public static let alert750ms = XRCHapticEffect(unchecked: 15)
    /// 16 1000 ms Alert 100%: the datasheet gives its length.
    public static let alert1000ms = XRCHapticEffect(unchecked: 16)
    /// 47 Buzz 1 100%.
    public static let buzz = XRCHapticEffect(unchecked: 47)
    /// 51 Buzz 5 20%.
    public static let buzz20 = XRCHapticEffect(unchecked: 51)

    // MARK: Pulses, transitions, ramps, hums

    /// 52 Pulsing Strong 1 100%.
    public static let pulsingStrong = XRCHapticEffect(unchecked: 52)
    /// 54 Pulsing Medium 1 100%.
    public static let pulsingMedium = XRCHapticEffect(unchecked: 54)
    /// 56 Pulsing Sharp 1 100%.
    public static let pulsingSharp = XRCHapticEffect(unchecked: 56)
    /// 58 Transition Click 1 100%.
    public static let transitionClick = XRCHapticEffect(unchecked: 58)
    /// 64 Transition Hum 1 100%.
    public static let transitionHum = XRCHapticEffect(unchecked: 64)
    /// 74 Transition Ramp Down Short Smooth 1, 100 to 0%.
    public static let rampDownShort = XRCHapticEffect(unchecked: 74)
    /// 86 Transition Ramp Up Short Smooth 1, 0 to 100%.
    public static let rampUpShort = XRCHapticEffect(unchecked: 86)
    /// 119 Smooth Hum 1 (no kick or brake pulse) 50%.
    public static let smoothHum = XRCHapticEffect(unchecked: 119)

    // MARK: Names

    /// The datasheet's names of effects 1–123. 118 stays in the table so that numbers match indexes; it is
    /// never offered.
    private static let names: [String] = [
        "Strong Click 100%", "Strong Click 60%", "Strong Click 30%",
        "Sharp Click 100%", "Sharp Click 60%", "Sharp Click 30%",
        "Soft Bump 100%", "Soft Bump 60%", "Soft Bump 30%",
        "Double Click 100%", "Double Click 60%", "Triple Click 100%",
        "Soft Fuzz 60%", "Strong Buzz 100%", "750 ms Alert 100%", "1000 ms Alert 100%",
        "Strong Click 1 100%", "Strong Click 2 80%", "Strong Click 3 60%", "Strong Click 4 30%",
        "Medium Click 1 100%", "Medium Click 2 80%", "Medium Click 3 60%",
        "Sharp Tick 1 100%", "Sharp Tick 2 80%", "Sharp Tick 3 60%",
        "Short Double Click Strong 1 100%", "Short Double Click Strong 2 80%",
        "Short Double Click Strong 3 60%", "Short Double Click Strong 4 30%",
        "Short Double Click Medium 1 100%", "Short Double Click Medium 2 80%", "Short Double Click Medium 3 60%",
        "Short Double Sharp Tick 1 100%", "Short Double Sharp Tick 2 80%", "Short Double Sharp Tick 3 60%",
        "Long Double Sharp Click Strong 1 100%", "Long Double Sharp Click Strong 2 80%",
        "Long Double Sharp Click Strong 3 60%", "Long Double Sharp Click Strong 4 30%",
        "Long Double Sharp Click Medium 1 100%", "Long Double Sharp Click Medium 2 80%",
        "Long Double Sharp Click Medium 3 60%",
        "Long Double Sharp Tick 1 100%", "Long Double Sharp Tick 2 80%", "Long Double Sharp Tick 3 60%",
        "Buzz 1 100%", "Buzz 2 80%", "Buzz 3 60%", "Buzz 4 40%", "Buzz 5 20%",
        "Pulsing Strong 1 100%", "Pulsing Strong 2 60%", "Pulsing Medium 1 100%", "Pulsing Medium 2 60%",
        "Pulsing Sharp 1 100%", "Pulsing Sharp 2 60%",
        "Transition Click 1 100%", "Transition Click 2 80%", "Transition Click 3 60%",
        "Transition Click 4 40%", "Transition Click 5 20%", "Transition Click 6 10%",
        "Transition Hum 1 100%", "Transition Hum 2 80%", "Transition Hum 3 60%",
        "Transition Hum 4 40%", "Transition Hum 5 20%", "Transition Hum 6 10%",
    ] + rampNames(direction: "Down", range: "100 to 0%") + rampNames(direction: "Up", range: "0 to 100%")
        + rampNames(direction: "Down", range: "50 to 0%") + rampNames(direction: "Up", range: "0 to 50%") + [
        "Long Buzz for Programmatic Stopping 100%",
        "Smooth Hum 1 50%", "Smooth Hum 2 40%", "Smooth Hum 3 30%", "Smooth Hum 4 20%", "Smooth Hum 5 10%",
    ]

    /// Twelve ramps per block: Long, Medium, Short; Smooth then Sharp; variants 1 and 2.
    private static func rampNames(direction: String, range: String) -> [String] {
        ["Smooth", "Sharp"].flatMap { shape in
            ["Long", "Medium", "Short"].flatMap { length in
                [1, 2].map { "Transition Ramp \(direction) \(length) \(shape) \($0), \(range)" }
            }
        }
    }
}
