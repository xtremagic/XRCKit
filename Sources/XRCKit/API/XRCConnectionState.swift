/// The state of the connection to the selected remote.
///
/// New states may be added in a minor release: handle unknown values with `@unknown default`
/// or `default` in a `switch`.
@nonexhaustive
public enum XRCConnectionState: Hashable, Sendable, CustomStringConvertible {
    /// No remote has been selected.
    case noSelection
    /// A remote is selected, but XRCKit isn't trying to reach it: not started, paused, or disconnected on
    /// request.
    case idle
    /// XRCKit is waiting for the selected remote: it is away, off, asleep, or Bluetooth is unavailable.
    /// XRCKit never connects to another remote meanwhile.
    case waitingForRemote
    /// The connection to the selected remote is being established.
    case connecting
    /// The selected remote is connected and ready.
    case connected

    public var description: String {
        switch self {
        case .noSelection: "no selection"
        case .idle: "idle"
        case .waitingForRemote: "waiting for remote"
        case .connecting: "connecting"
        case .connected: "connected"
        }
    }
}
