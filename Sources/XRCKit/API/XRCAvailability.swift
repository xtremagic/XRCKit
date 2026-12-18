/// Whether Bluetooth can be used on this device.
///
/// This set mirrors the states of the system and is closed: it won't grow in a minor release.
public enum XRCAvailability: Hashable, Sendable, CustomStringConvertible {
    /// XRCKit hasn't started using Bluetooth yet. Nothing is requested before ``XRCRemote/start()``,
    /// ``XRCRemote/select()`` or ``XRCRemote/nearbyRemotes()``. Also while the system picker is open, if
    /// XRCKit stopped using Bluetooth for it (see ``XRCRemote/select()``).
    case notStarted
    /// This device doesn't support Bluetooth Low Energy.
    case unsupported
    /// The user hasn't allowed this app to use Bluetooth.
    case unauthorized
    /// Bluetooth is off, or temporarily unavailable.
    case poweredOff
    /// Bluetooth is ready.
    case poweredOn

    public var description: String {
        switch self {
        case .notStarted: "not started"
        case .unsupported: "unsupported"
        case .unauthorized: "unauthorized"
        case .poweredOff: "powered off"
        case .poweredOn: "powered on"
        }
    }
}
