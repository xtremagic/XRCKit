/// Something that happened on the selected remote.
///
/// For most apps only ``kind`` matters:
///
/// ```swift
/// for await event in remote.events() where event.kind == .buttonPressed {
///     next()
/// }
/// ```
///
/// The other properties say how much XRCKit knows about the event. What they contain depends on the
/// remote's firmware: see <doc:EventsAndTiming>.
public struct XRCEvent: Hashable, Sendable, CustomStringConvertible {
    /// What happened.
    ///
    /// New kinds may be added in a minor release: handle unknown values with `@unknown default`
    /// or `default` in a `switch`. `allCases` lists the kinds this version of XRCKit knows.
    @nonexhaustive
    public enum Kind: Hashable, Sendable, CaseIterable, CustomStringConvertible {
        /// The button went down.
        case buttonPressed
        /// The button went up. It can arrive without a preceding ``buttonPressed`` when the button was
        /// already held before XRCKit knew its state.
        case buttonReleased
        /// A magnet came close to the remote's magnetic sensor.
        case magnetDetected
        /// The magnet moved away from the sensor.
        case magnetRemoved
        /// The remote was tapped.
        case tap
        /// The remote was tapped twice in quick succession.
        case doubleTap

        public var description: String {
            switch self {
            case .buttonPressed: "button pressed"
            case .buttonReleased: "button released"
            case .magnetDetected: "magnet detected"
            case .magnetRemoved: "magnet removed"
            case .tap: "tap"
            case .doubleTap: "double tap"
            }
        }
    }

    /// What happened.
    public let kind: Kind
    /// When XRCKit received the event from Bluetooth (monotonic clock, keeps counting while the device
    /// sleeps). Always known.
    public let receivedAt: ContinuousClock.Instant
    /// When the event physically happened on the remote, as an interval that contains the true instant.
    ///
    /// `nil` when the remote doesn't timestamp its events, or when XRCKit can't relate the remote's clock
    /// to this device's: XRCKit never makes up a time it doesn't know.
    public let occurredAt: XRCEventTime?
    /// The remote's numbering of the event. `nil` when the remote doesn't number its events.
    public let sequence: XRCEventSequence?

    package init(kind: Kind, receivedAt: ContinuousClock.Instant, occurredAt: XRCEventTime? = nil,
                 sequence: XRCEventSequence? = nil) {
        self.kind = kind
        self.receivedAt = receivedAt
        self.occurredAt = occurredAt
        self.sequence = sequence
    }

    public var description: String { kind.description }

    /// The age the event is known to have reached at `now`: from ``occurredAt`` when known, the latest
    /// possible instant counting; from ``receivedAt`` otherwise.
    func minimumAge(at now: ContinuousClock.Instant) -> Duration {
        now - (occurredAt?.latest ?? receivedAt)
    }
}

/// An estimate of when an event happened on the remote, with its uncertainty.
public struct XRCEventTime: Hashable, Sendable {
    /// The earliest instant the event can have happened.
    public let earliest: ContinuousClock.Instant
    /// The latest instant the event can have happened.
    public let latest: ContinuousClock.Instant

    package init(earliest: ContinuousClock.Instant, latest: ContinuousClock.Instant) {
        precondition(earliest <= latest, "earliest must not be after latest")
        self.earliest = earliest
        self.latest = latest
    }

    /// The middle of the interval.
    public var estimate: ContinuousClock.Instant { earliest + (latest - earliest) / 2 }
    /// Half the width of the interval: the true instant is within ``estimate`` ± this duration.
    public var uncertainty: Duration { (latest - earliest) / 2 }
}

/// How the remote numbered an event.
public struct XRCEventSequence: Hashable, Sendable {
    /// The number the remote gave the event, counting the remote's events since it started. It wraps
    /// around: compare numbers only to detect gaps, as ``missedBefore`` does.
    public let number: Int
    /// How many events the remote reported just before this one that XRCKit didn't receive. Usually 0.
    ///
    /// Events missed while disconnected aren't counted: XRCKit never delivers what happened before a
    /// connection was ready.
    public let missedBefore: Int

    package init(number: Int, missedBefore: Int) {
        self.number = number
        self.missedBefore = missedBefore
    }
}
