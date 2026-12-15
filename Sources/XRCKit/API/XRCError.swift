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
    /// The connected remote doesn't offer this feature with its firmware (see
    /// ``XRCDeviceInfo/capabilities``).
    case unsupported(XRCFeature)
    /// XRCKit can't use the connected remote's firmware (see ``XRCFirmwareSupport/unsupported``).
    case incompatibleFirmware
    /// The remote is already doing this (for example, a vibration is playing).
    case busy
    /// A newer request replaced this one before it was sent (see ``XRCRemote/showText(_:)``).
    case superseded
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
        case .unsupported(let feature): "The remote doesn't support this feature (\(feature))."
        case .incompatibleFirmware: "The remote's firmware isn't supported by this version of XRCKit."
        case .busy: "The remote is busy."
        case .superseded: "A newer request replaced this one."
        case .invalidArgument(let detail): "Invalid argument: \(detail)"
        case .communicationFailed(let detail): "Bluetooth communication failed: \(detail)"
        }
    }
}
