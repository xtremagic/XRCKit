/// An error reported by XRCKit.
///
/// Every throwing method of XRCKit throws this type. New cases may be added in a minor release:
/// end a `switch` that doesn't list every case with `default`.
@nonexhaustive
public enum XRCError: Error, Hashable, Sendable, CustomStringConvertible {
    /// Bluetooth can't be used; the associated value says why.
    case bluetoothUnavailable(XRCAvailability)
    /// No remote has been selected.
    case noSelection
    /// The user closed the selection without choosing a remote.
    case selectionCancelled
    /// The selection couldn't be completed.
    case selectionFailed
    /// The method belongs to the other selection mode (see ``XRCRemote/selectionMode``).
    case wrongSelectionMode
    /// The selected remote isn't connected.
    case notConnected
    /// The operation didn't complete in time.
    case timedOut
    /// The waiting task was cancelled.
    case cancelled
    /// The remote's firmware is too old for this feature. It can be updated with an official app.
    case firmwareUpdateRequired
    /// The remote is already doing this (for example, a vibration is playing).
    case busy
    /// A value is out of range.
    case invalidArgument(String)
    /// Bluetooth communication failed.
    case communicationFailed(String)

    public var description: String {
        switch self {
        case .bluetoothUnavailable(let availability): "Bluetooth is unavailable (\(availability))."
        case .noSelection: "No remote has been selected."
        case .selectionCancelled: "The selection was cancelled."
        case .selectionFailed: "The remote couldn't be selected."
        case .wrongSelectionMode: "This method isn't available in the current selection mode."
        case .notConnected: "The remote isn't connected."
        case .timedOut: "The operation timed out."
        case .cancelled: "The operation was cancelled."
        case .firmwareUpdateRequired: "The remote's firmware must be updated to use this feature."
        case .busy: "The remote is busy."
        case .invalidArgument(let detail): "Invalid argument: \(detail)"
        case .communicationFailed(let detail): "Bluetooth communication failed: \(detail)"
        }
    }
}
