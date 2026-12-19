import Foundation

extension XRCRemote {
    /// Whether this remote uses Core Bluetooth, as every remote an app creates does; `false` for a virtual
    /// remote made by XRCKitTesting. For the package's own modules (XRCKitUI says when a remote is virtual).
    package var usesCoreBluetooth: Bool { backend.central is CoreBluetoothCentral }

    /// The configuration's `connectsAutomatically`, for the package's own modules (XRCKitUI tells why a
    /// remembered remote isn't connected).
    package var connectsAutomatically: Bool { configuredToConnectAutomatically }
}
