/// One step of a vibration pattern: a vibration at a strength, or a pause.
///
/// Vibration steps don't depend on the remote's haptic chip. Durations are multiples of ``resolution``
/// (20 ms); a vibration lasts at least 20 ms, a pause at least ``minimumPause`` (40 ms). A pattern checks its
/// steps when you create it: see ``XRCHapticPattern/init(_:name:)``.
///
/// A pause is a real silence, so only a remote that announces ``XRCFeature/vibrationPauses`` plays it.
/// Firmware 2.1.x has no silent level: a pattern with a pause is refused there with
/// ``XRCError/unsupported(_:)``, never approximated. Separate vibrations by changes of strength instead, or
/// use library effects, whose waits are silent.
public struct XRCHapticStep: Hashable, Sendable {
    /// What a step does.
    @nonexhaustive
    public enum Kind: Hashable, Sendable {
        /// The motor vibrates at this strength.
        case vibration(XRCVibration.Strength)
        /// The motor is off.
        case pause
    }

    public let kind: Kind
    /// How long the step lasts, as requested: what the remote is asked to play, not a measurement of the
    /// motor, which takes a few milliseconds to start and stop.
    public let duration: Duration

    /// The time resolution of vibration steps.
    public static let resolution: Duration = .milliseconds(20)
    /// The shortest pause (the protocol can't express a 20 ms pause).
    public static let minimumPause: Duration = .milliseconds(40)

    /// A vibration. The duration must be a multiple of 20 ms, at least 20 ms.
    public static func vibrate(_ strength: XRCVibration.Strength = .medium, for duration: Duration) -> XRCHapticStep {
        XRCHapticStep(kind: .vibration(strength), duration: duration.snappedToMilliseconds)
    }

    /// A silence, played only by remotes with ``XRCFeature/vibrationPauses``. The duration must be a multiple of
    /// 20 ms, at least 40 ms.
    public static func pause(_ duration: Duration) -> XRCHapticStep {
        XRCHapticStep(kind: .pause, duration: duration.snappedToMilliseconds)
    }

    /// The room the step takes in a pattern, which holds at most ``XRCHapticPattern/maximumSlots``: one slot per
    /// started 1.28 s.
    public var slotCount: Int {
        guard let milliseconds = try? duration.wholeMilliseconds(multipleOf: 20) else { return 1 }
        return FreeHapticCodec.byteCount(milliseconds: max(milliseconds, 20))
    }

    var level: UInt8 {
        switch kind {
        case .vibration(let strength): strength.level
        case .pause: 0
        }
    }

    func check() throws(XRCError) {
        let milliseconds = try duration.wholeMilliseconds(multipleOf: 20, what: kind == .pause ? "a pause" : "a vibration")
        switch kind {
        case .vibration:
            guard milliseconds >= 20 else { throw .invalidArgument("a vibration lasts at least 20 ms") }
        case .pause:
            guard milliseconds >= 40 else { throw .invalidArgument("a pause lasts at least 40 ms") }
        }
    }
}

/// One step of a library-effect pattern: an effect of the haptic chip, or a wait.
///
/// Waits are real silences, also on firmware 2.1.x. A pattern holds at most
/// ``XRCHapticPattern/maximumEffectSteps`` steps, waits included.
public struct XRCHapticEffectStep: Hashable, Sendable {
    /// What a step does.
    @nonexhaustive
    public enum Kind: Hashable, Sendable {
        /// The chip plays this library effect.
        case effect(XRCHapticEffect)
        /// The motor is off for the step's duration.
        case wait
    }

    public let kind: Kind
    /// A wait's duration; an effect's documented length (``XRCHapticEffect/documentedDuration``), or `nil`
    /// when it isn't documented.
    public let duration: Duration?

    /// The time resolution of waits.
    public static let waitResolution: Duration = .milliseconds(10)
    /// The longest wait.
    public static let maximumWait: Duration = .milliseconds(1270)

    /// A library effect.
    public static func effect(_ effect: XRCHapticEffect) -> XRCHapticEffectStep {
        XRCHapticEffectStep(kind: .effect(effect), duration: effect.documentedDuration)
    }

    /// A silence: a multiple of 10 ms, from 10 ms to 1.27 s.
    public static func wait(_ duration: Duration) -> XRCHapticEffectStep {
        XRCHapticEffectStep(kind: .wait, duration: duration.snappedToMilliseconds)
    }

    /// The protocol byte: the effect number, or `0x80` plus the wait in tens of milliseconds.
    var byte: UInt8 {
        switch kind {
        case .effect(let effect): UInt8(effect.number)
        case .wait: 0x80 | UInt8(clamping: ((try? duration?.wholeMilliseconds(multipleOf: 10)) ?? 0) / 10)
        }
    }

    func check() throws(XRCError) {
        guard case .wait = kind else { return }
        let milliseconds = try (duration ?? .zero).wholeMilliseconds(multipleOf: 10, what: "a wait")
        guard (10...1270).contains(milliseconds) else {
            throw .invalidArgument("a wait lasts from 10 ms to 1.27 s")
        }
    }
}

/// How long a pattern plays.
@nonexhaustive
public enum XRCHapticDuration: Hashable, Sendable, CustomStringConvertible {
    /// Every step has a length: the sum of what the remote is asked to play. Nominal, not measured.
    case nominal(Duration)
    /// The pattern holds library effects whose length isn't documented: it lasts at least this long (its
    /// waits and the effects whose length is documented).
    case atLeast(Duration)

    /// The duration, or the shortest one for ``atLeast(_:)``.
    public var minimum: Duration {
        switch self {
        case .nominal(let duration), .atLeast(let duration): duration
        }
    }

    /// True when every step's length is known.
    public var isKnown: Bool {
        if case .nominal = self { true } else { false }
    }

    public var description: String {
        switch self {
        case .nominal(let duration): "\(duration.wholeMilliseconds) ms"
        case .atLeast(let duration): "at least \(duration.wholeMilliseconds) ms"
        }
    }

    func adding(_ duration: Duration) -> XRCHapticDuration {
        switch self {
        case .nominal(let value): .nominal(value + duration)
        case .atLeast(let value): .atLeast(value + duration)
        }
    }
}

/// What the remote plays: vibration steps, library effects, or both, for remotes with different hardware.
///
/// Build a pattern from vibration steps, which any remote with ``XRCFeature/vibration`` plays, or from the
/// effects of the haptic chip's library (``XRCFeature/hapticEffects``). Every check happens when you create
/// it: an invalid pattern throws ``XRCError/invalidArgument(_:)`` with the reason, and nothing is ever cut,
/// rounded or converted.
///
/// ```swift
/// // A long vibration, then a short one: any remote.
/// let knock = try XRCHapticPattern([
///     .vibrate(.strong, for: .milliseconds(600)),
///     .vibrate(.light, for: .milliseconds(100)),
/// ])
/// // Two clicks separated by a silence: remotes with library effects.
/// let twoClicks = try XRCHapticPattern(effects: [
///     .effect(.strongClick), .wait(.milliseconds(150)), .effect(.strongClick),
/// ])
/// try await remote.haptics.play(twoClicks)
/// ```
///
/// The predefined patterns (``predefined``) carry two versions: library effects first, used when the remote
/// has them, and vibration steps for a remote without them. ``XRCHaptics/supports(_:)`` tells whether the
/// connected remote can play a pattern.
public struct XRCHapticPattern: Hashable, Sendable {
    /// The pattern's name: set for the predefined patterns, optional for yours.
    public let name: String?
    /// The vibration steps, if the pattern has a version made of them.
    public let steps: [XRCHapticStep]?
    /// The library effects, if the pattern has a version made of them.
    public let effectSteps: [XRCHapticEffectStep]?
    /// Whether ``effectSteps`` is played rather than ``steps`` when the remote offers both.
    let prefersEffects: Bool

    /// The most slots a vibration pattern takes (bytes of the Free Haptic characteristic). A step takes one
    /// slot per started 1.28 s: see ``XRCHapticStep/slotCount``.
    public static let maximumSlots = 50
    /// The most steps of a library-effect pattern, waits included.
    public static let maximumEffectSteps = 8

    /// A pattern of vibration steps.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if a duration isn't a multiple of 20 ms, a vibration is
    ///   shorter than 20 ms, a pause shorter than 40 ms, the pattern holds no vibration, or it takes more than
    ///   ``maximumSlots`` slots.
    public init(_ steps: [XRCHapticStep], name: String? = nil) throws(XRCError) {
        try Self.check(steps)
        self.init(name: name, steps: steps, effectSteps: nil, prefersEffects: false)
    }

    /// A pattern of library effects and waits.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if it holds no effect, more than ``maximumEffectSteps``
    ///   steps, or a wait that isn't a multiple of 10 ms from 10 ms to 1.27 s.
    public init(effects: [XRCHapticEffectStep], name: String? = nil) throws(XRCError) {
        try Self.check(effects)
        self.init(name: name, steps: nil, effectSteps: effects, prefersEffects: true)
    }

    /// One vibration.
    public init(_ vibration: XRCVibration) {
        self.init(name: nil, steps: [.vibrate(vibration.strength, for: vibration.duration)], effectSteps: nil,
                  prefersEffects: false)
    }

    /// One vibration.
    public static func vibration(_ vibration: XRCVibration) -> XRCHapticPattern {
        XRCHapticPattern(vibration)
    }

    init(name: String?, steps: [XRCHapticStep]?, effectSteps: [XRCHapticEffectStep]?, prefersEffects: Bool) {
        self.name = name
        self.steps = steps
        self.effectSteps = effectSteps
        self.prefersEffects = prefersEffects
    }

    /// The duration of the version a remote with every feature plays; ``XRCHaptics/expectedDuration(of:)``
    /// gives it for the connected remote.
    public var duration: XRCHapticDuration {
        renderings.first.map(Self.duration(of:)) ?? .nominal(.zero)
    }

    /// The pattern's versions, in order of preference: a remote plays the first one it can.
    public var versions: [XRCHapticPlayback.Version] {
        renderings.map { rendering in
            if case .effects = rendering { .effects } else { .vibrationSteps }
        }
    }

    /// True if the vibration steps hold a pause (they then need ``XRCFeature/vibrationPauses``).
    public var hasPauses: Bool {
        steps?.contains { $0.kind == .pause } ?? false
    }

    // MARK: Versions

    enum Rendering: Hashable {
        case vibration([XRCHapticStep])
        case effects([XRCHapticEffectStep])

        /// The features a remote needs to play this version.
        var requirements: [XRCFeature] {
            switch self {
            case .vibration(let steps):
                steps.contains { $0.kind == .pause } ? [.vibration, .vibrationPauses] : [.vibration]
            case .effects:
                [.hapticEffects]
            }
        }
    }

    /// The versions, in order of preference.
    var renderings: [Rendering] {
        let vibration = steps.map(Rendering.vibration)
        let effects = effectSteps.map(Rendering.effects)
        return (prefersEffects ? [effects, vibration] : [vibration, effects]).compactMap { $0 }
    }

    static func duration(of rendering: Rendering) -> XRCHapticDuration {
        switch rendering {
        case .vibration(let steps):
            return .nominal(steps.reduce(.zero) { $0 + $1.duration })
        case .effects(let steps):
            let known = steps.reduce(Duration.zero) { $0 + ($1.duration ?? .zero) }
            return steps.contains { $0.duration == nil } ? .atLeast(known) : .nominal(known)
        }
    }

    static func check(_ steps: [XRCHapticStep]) throws(XRCError) {
        for step in steps { try step.check() }
        guard steps.contains(where: { $0.kind != .pause }) else {
            throw .invalidArgument("a vibration pattern needs at least one vibration")
        }
        let slots = steps.reduce(0) { $0 + $1.slotCount }
        guard slots <= maximumSlots else {
            throw .invalidArgument("the pattern takes \(slots) slots; the remote takes at most \(maximumSlots) (one per started 1.28 s of each step)")
        }
    }

    static func check(_ steps: [XRCHapticEffectStep]) throws(XRCError) {
        for step in steps { try step.check() }
        guard steps.count <= maximumEffectSteps else {
            throw .invalidArgument("an effect pattern holds at most \(maximumEffectSteps) steps, waits included, not \(steps.count)")
        }
        guard steps.contains(where: { $0.kind != .wait }) else {
            throw .invalidArgument("an effect pattern needs at least one effect")
        }
    }
}

// MARK: Predefined patterns

extension XRCHapticPattern {
    /// Every predefined pattern, in the order of this list.
    public static let predefined: [XRCHapticPattern] = [
        .confirmation, .notification, .success, .warning, .error,
        .shortPulse, .longPulse, .doublePulse, .triplePulse,
        .discreetTap, .softClick, .secretSignal, .countdown, .heartbeat, .softHeartbeat,
    ]

    private static func ms(_ value: Int) -> Duration { .milliseconds(value) }

    private static func make(_ name: String, effects: [XRCHapticEffectStep]?, steps: [XRCHapticStep]?,
                             prefersEffects: Bool = true) -> XRCHapticPattern {
        XRCHapticPattern(name: name, steps: steps, effectSteps: effects, prefersEffects: prefersEffects)
    }

    /// One crisp click: an action was accepted. Effect: Strong Click 100%. Without effects: strong, 40 ms.
    public static let confirmation = make("Confirmation", effects: [.effect(.strongClick)],
                                          steps: [.vibrate(.strong, for: ms(40))])
    /// Two soft bumps: something needs attention. Effects: Soft Bump 100%, 120 ms wait, Soft Bump 100%.
    /// Without effects: two light 80 ms vibrations 120 ms apart (needs pauses).
    public static let notification = make("Notification",
                                          effects: [.effect(.softBump), .wait(ms(120)), .effect(.softBump)],
                                          steps: [.vibrate(.light, for: ms(80)), .pause(ms(120)), .vibrate(.light, for: ms(80))])
    /// A rising swell, then a click. Effects: Ramp Up Short Smooth 1, Strong Click 100%. Without effects:
    /// light, medium, then strong.
    public static let success = make("Success", effects: [.effect(.rampUpShort), .effect(.strongClick)],
                                     steps: [.vibrate(.light, for: ms(100)), .vibrate(.medium, for: ms(100)),
                                             .vibrate(.strong, for: ms(60))])
    /// A pulsing vibration. Effect: Pulsing Strong 1 100%. Without effects: strong and light alternating.
    public static let warning = make("Warning", effects: [.effect(.pulsingStrong)],
                                     steps: [.vibrate(.strong, for: ms(120)), .vibrate(.light, for: ms(80)),
                                             .vibrate(.strong, for: ms(120)), .vibrate(.light, for: ms(80)),
                                             .vibrate(.strong, for: ms(120))])
    /// A buzz, a silence, a buzz. Effects: Buzz 1 100%, 100 ms wait, Buzz 1 100%. Without effects: two strong
    /// 160 ms vibrations 100 ms apart (needs pauses).
    public static let error = make("Error", effects: [.effect(.buzz), .wait(ms(100)), .effect(.buzz)],
                                   steps: [.vibrate(.strong, for: ms(160)), .pause(ms(100)), .vibrate(.strong, for: ms(160))])
    /// One short vibration: medium, 80 ms (``XRCVibration/short``). Without vibration steps: Buzz 1 100%.
    public static let shortPulse = make("Short Pulse", effects: [.effect(.buzz)],
                                        steps: [.vibrate(.medium, for: ms(80))], prefersEffects: false)
    /// One long vibration: strong, 600 ms (``XRCVibration/long``). Without vibration steps: 750 ms Alert.
    public static let longPulse = make("Long Pulse", effects: [.effect(.alert750ms)],
                                       steps: [.vibrate(.strong, for: ms(600))], prefersEffects: false)
    /// Two quick clicks. Effect: Double Click 100%. Without effects: two medium 60 ms vibrations 80 ms apart
    /// (needs pauses).
    public static let doublePulse = make("Double Pulse", effects: [.effect(.doubleClick)],
                                         steps: [.vibrate(.medium, for: ms(60)), .pause(ms(80)), .vibrate(.medium, for: ms(60))])
    /// Three quick clicks. Effect: Triple Click 100%. Without effects: three medium 60 ms vibrations 80 ms apart
    /// (needs pauses).
    public static let triplePulse = make("Triple Pulse", effects: [.effect(.tripleClick)],
                                         steps: [.vibrate(.medium, for: ms(60)), .pause(ms(80)), .vibrate(.medium, for: ms(60)),
                                                 .pause(ms(80)), .vibrate(.medium, for: ms(60))])
    /// A faint, crisp click. Effect: Sharp Click 30%. Without effects: light, 20 ms.
    public static let discreetTap = make("Discreet Tap", effects: [.effect(.sharpClick30)],
                                         steps: [.vibrate(.light, for: ms(20))])
    /// A rounded, gentle bump. Effect: Soft Bump 100%. Without effects: light, 40 ms.
    public static let softClick = make("Soft Click", effects: [.effect(.softBump)],
                                       steps: [.vibrate(.light, for: ms(40))])
    /// A very faint double click. Effect: Short Double Click Strong 4 30%. Without effects: two light 40 ms
    /// vibrations 80 ms apart (needs pauses).
    public static let secretSignal = make("Secret Signal", effects: [.effect(.shortDoubleClick30)],
                                          steps: [.vibrate(.light, for: ms(40)), .pause(ms(80)), .vibrate(.light, for: ms(40))])
    /// Tick, tick, tick, then a click, 400 ms apart. Effects: Sharp Tick 1 100% three times, Strong Click
    /// 100%. Without effects: light ticks and a strong pulse (needs pauses).
    public static let countdown = make("Countdown",
                                       effects: [.effect(.sharpTick), .wait(ms(400)), .effect(.sharpTick), .wait(ms(400)),
                                                 .effect(.sharpTick), .wait(ms(400)), .effect(.strongClick)],
                                       steps: [.vibrate(.light, for: ms(40)), .pause(ms(400)), .vibrate(.light, for: ms(40)),
                                               .pause(ms(400)), .vibrate(.light, for: ms(40)), .pause(ms(400)),
                                               .vibrate(.strong, for: ms(80))])
    /// A strong-soft beat, twice. Effects: Strong Click 100% and 60%, 120 ms apart; 500 ms; again. Without
    /// effects: strong then medium beats (needs pauses).
    public static let heartbeat = make("Heartbeat",
                                       effects: [.effect(.strongClick), .wait(ms(120)), .effect(.strongClick60), .wait(ms(500)),
                                                 .effect(.strongClick), .wait(ms(120)), .effect(.strongClick60)],
                                       steps: [.vibrate(.strong, for: ms(60)), .pause(ms(120)), .vibrate(.medium, for: ms(60)),
                                               .pause(ms(500)), .vibrate(.strong, for: ms(60)), .pause(ms(120)),
                                               .vibrate(.medium, for: ms(60))])
    /// The heartbeat's rhythm, faint. Effects: Strong Click 30% and Soft Bump 30%, 120 ms apart; 500 ms;
    /// again. Without effects: light beats (needs pauses).
    public static let softHeartbeat = make("Soft Heartbeat",
                                           effects: [.effect(.strongClick30), .wait(ms(120)), .effect(.softBump30), .wait(ms(500)),
                                                     .effect(.strongClick30), .wait(ms(120)), .effect(.softBump30)],
                                           steps: [.vibrate(.light, for: ms(60)), .pause(ms(120)), .vibrate(.light, for: ms(40)),
                                                   .pause(ms(500)), .vibrate(.light, for: ms(60)), .pause(ms(120)),
                                                   .vibrate(.light, for: ms(40))])
}

// MARK: Durations

extension Duration {
    /// Whole milliseconds, rounded down.
    var wholeMilliseconds: Int {
        let parts = components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }

    /// The whole millisecond within 1 µs of this duration, or the duration unchanged. Durations built from a
    /// `Double` aren't exact (`.seconds(1.2)` is 1.199999999999999968 s): they are taken as the millisecond
    /// they were meant to be; anything further from a whole millisecond is kept, and refused when checked.
    var snappedToMilliseconds: Duration {
        let parts = components
        let perMillisecond: Int64 = 1_000_000_000_000_000
        let tolerance: Int64 = 1_000_000_000_000
        guard parts.seconds >= 0, parts.attoseconds >= 0, parts.seconds < Int64(Int.max / 2000) else { return self }
        let remainder = parts.attoseconds % perMillisecond
        if remainder == 0 { return self }
        if remainder <= tolerance { return .milliseconds(wholeMilliseconds) }
        if perMillisecond - remainder <= tolerance { return .milliseconds(wholeMilliseconds + 1) }
        return self
    }

    /// The duration in milliseconds if it is an exact, non-negative multiple of `step` milliseconds.
    func wholeMilliseconds(multipleOf step: Int, what: String = "a duration") throws(XRCError) -> Int {
        let parts = components
        guard parts.seconds >= 0, parts.attoseconds >= 0, parts.attoseconds % 1_000_000_000_000_000 == 0,
              parts.seconds < Int64(Int.max / 2000) else {
            throw .invalidArgument("\(what) must be a whole number of milliseconds")
        }
        let milliseconds = wholeMilliseconds
        guard milliseconds % step == 0 else {
            let lower = milliseconds / step * step
            throw .invalidArgument("\(what) must be a multiple of \(step) ms: \(milliseconds) ms isn't (\(lower) or \(lower + step) ms would be)")
        }
        return milliseconds
    }
}
