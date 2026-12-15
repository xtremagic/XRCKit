/// Something that happened on the selected remote.
///
/// New events may be added in a minor release: handle unknown values with `@unknown default`
/// or `default` in a `switch`.
@nonexhaustive
public enum XRCEvent: Hashable, Sendable, CustomStringConvertible {
    /// The button went down.
    case buttonPressed
    /// The button went up.
    ///
    /// If the button was already held when the connection was made, this event can arrive without a
    /// preceding ``buttonPressed``.
    case buttonReleased

    public var description: String {
        switch self {
        case .buttonPressed: "button pressed"
        case .buttonReleased: "button released"
        }
    }
}
