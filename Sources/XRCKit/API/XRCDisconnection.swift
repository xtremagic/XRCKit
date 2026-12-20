import Foundation

/// How a connection ended.
public struct XRCDisconnection: Hashable, Sendable {
    /// Why a connection ended.
    ///
    /// New reasons may be added in a minor release: handle unknown values with `default` in a `switch`.
    @nonexhaustive
    public enum Reason: Hashable, Sendable, CustomStringConvertible {
        /// The app ended it: ``XRCRemote/disconnect()``, ``XRCRemote/pause()``, ``XRCRemote/forget()``, another
        /// selection, the system picker (see ``XRCRemote/select()``), or the remote was removed from the
        /// system's accessories.
        case requested
        /// The link was lost: the remote went out of range, was switched off, went to sleep, or restarted.
        /// XRCKit keeps trying to reconnect while started.
        case connectionLost
        /// Bluetooth was turned off or became unavailable.
        case bluetoothUnavailable
        /// XRCKit couldn't read the remote's state after connecting, and dropped the connection to try
        /// again.
        case preparationFailed

        public var description: String {
            switch self {
            case .requested: "requested"
            case .connectionLost: "connection lost"
            case .bluetoothUnavailable: "Bluetooth unavailable"
            case .preparationFailed: "preparation failed"
            }
        }
    }

    public let reason: Reason
    /// When XRCKit learned that the connection ended.
    public let date: Date

    package init(reason: Reason, date: Date) {
        self.reason = reason
        self.date = date
    }
}
