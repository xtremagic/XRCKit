/// How an event stream delivers taps and double taps. Choose it for each stream with
/// ``XRCRemote/events(maximumAge:taps:)``; other events are never affected.
///
/// The remote's accelerometer chip reports the first touch of a double tap as a tap before it knows a
/// second touch will follow. See <doc:EventsAndTiming> for the details and the current limits.
///
/// New modes may be added in a minor release: handle unknown values with `@unknown default` or `default`
/// in a `switch`.
@nonexhaustive
public enum XRCTapMode: Hashable, Sendable, CaseIterable, CustomStringConvertible {
    /// One gesture, one event: a double tap is delivered alone, never after a tap for its first touch.
    ///
    /// A double tap is delivered as soon as it is received. A tap is held until XRCKit is sure it isn't the
    /// first touch of a double tap, about 350 ms after its reception; a double tap received meanwhile
    /// replaces it. Two taps are never merged into a double tap: only the remote recognizes double taps.
    /// When the remote already reports exclusive gestures, nothing is held.
    case exclusive
    /// Taps and double taps as the remote reports them, as soon as they are received. With firmware 2.1.x,
    /// a double tap arrives after a tap for its first touch.
    case immediate

    public var description: String {
        switch self {
        case .exclusive: "exclusive"
        case .immediate: "immediate"
        }
    }
}
