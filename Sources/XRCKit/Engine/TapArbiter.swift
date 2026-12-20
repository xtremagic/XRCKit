/// Turns the taps a remote reports into exclusive gestures, for one stream in ``XRCTapMode/exclusive``.
///
/// Firmware 2.1.x relays the two interrupts of its accelerometer chip: the first touch of a double tap is
/// reported as a tap, then the double tap. The arbiter holds each tap for ``window``, counted from its
/// reception:
/// - a double tap received within the window replaces the tap: the tap is dropped, the double tap delivered
///   at once;
/// - another tap, or the end of the window, releases the tap: two taps are never merged into a double tap;
/// - a double tap with no tap held is delivered at once;
/// - every other event is delivered at once, even while a tap is held.
///
/// Decisions depend on reception times: an event received within the window is handled as such, even if
/// it reaches the arbiter later. The timer that releases a held tap fires ``timerGrace`` after the
/// deadline, so that a double tap received in time but still on its way isn't overtaken; a timer delayed
/// further than that releases the tap before such a double tap, which then follows it. A held tap whose
/// window ended before a later event is released first, to keep the order.
struct TapArbiter {
    /// The window of firmware 2.1.x on the XRC prototype (2026-12-15).
    ///
    /// Provisional: the accelerometer accepts a second touch up to about 269 ms after the first (LSM6DS3
    /// `INT_DUR2` = `0x7F` at 833 Hz), then the firmware's loop (up to 50 ms) and the Bluetooth connection
    /// interval (about 30 ms) add their jitter. Reception intervals measured on the prototype: 63–269 ms
    /// between the tap and its double tap. To be measured again on the final hardware.
    static let defaultWindow: Duration = .milliseconds(350)

    /// How long after a held tap's deadline its timer fires.
    static let timerGrace: Duration = .milliseconds(5)

    /// An event to deliver, and how long the arbiter deliberately held it. The hold isn't counted in the
    /// event's age (``XRCRemote/events(maximumAge:taps:)``); any further delay is.
    struct Delivery: Equatable, Sendable {
        let event: XRCEvent
        let heldFor: Duration
    }

    let window: Duration
    private(set) var held: XRCEvent?

    init(window: Duration = Self.defaultWindow) {
        precondition(window >= .zero, "the window must not be negative")
        self.window = window
    }

    /// When the held tap is due, if there is one.
    var deadline: ContinuousClock.Instant? { held.map { $0.receivedAt + window } }

    /// An event received from the remote. `arbitrate` is false when the remote already reports exclusive
    /// gestures: events then pass unchanged.
    mutating func receive(_ event: XRCEvent, arbitrate: Bool = true) -> [Delivery] {
        var deliveries: [Delivery] = []
        if let tap = held, let due = deadline, event.receivedAt > due {
            deliveries.append(Delivery(event: tap, heldFor: window))
            held = nil
        }
        guard arbitrate else {
            deliveries.append(Delivery(event: event, heldFor: .zero))
            return deliveries
        }
        switch event.kind {
        case .tap:
            if let previous = held {
                // A new tap: the previous one was not the start of a double tap.
                deliveries.append(Delivery(event: previous, heldFor: event.receivedAt - previous.receivedAt))
            }
            held = event
        case .doubleTap:
            if let replaced = held {
                held = nil
                deliveries.append(Delivery(event: Self.merging(replaced, into: event), heldFor: .zero))
            } else {
                deliveries.append(Delivery(event: event, heldFor: .zero))
            }
        default:
            deliveries.append(Delivery(event: event, heldFor: .zero))
        }
        return deliveries
    }

    /// Releases the held tap if its window has ended at `now`.
    mutating func expire(at now: ContinuousClock.Instant) -> [Delivery] {
        guard let tap = held, let due = deadline, now >= due else { return [] }
        held = nil
        return [Delivery(event: tap, heldFor: window)]
    }

    /// Drops the held tap: the connection ended before its window did.
    mutating func reset() {
        held = nil
    }

    /// The double tap that replaces a tap keeps the count of events lost before that tap (protocol 2.2).
    private static func merging(_ tap: XRCEvent, into doubleTap: XRCEvent) -> XRCEvent {
        guard let lost = tap.sequence?.missedBefore, lost > 0, let sequence = doubleTap.sequence else { return doubleTap }
        return XRCEvent(kind: doubleTap.kind, receivedAt: doubleTap.receivedAt, occurredAt: doubleTap.occurredAt,
                        sequence: XRCEventSequence(number: sequence.number, missedBefore: sequence.missedBefore + lost))
    }
}
