import Foundation

/// A remote chosen by the user.
public struct XRCRemoteIdentity: Hashable, Sendable, Identifiable, CustomStringConvertible {
    /// The identifier the system gives this remote on this device. It differs between devices.
    public let id: UUID
    /// The remote's name, for display.
    public let name: String

    package init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }

    public var description: String { name }
}

/// A remote found nearby, in ``XRCSelectionMode/coreBluetooth`` mode.
public struct XRCNearbyRemote: Hashable, Sendable, Identifiable {
    /// The identifier the system gives this remote on this device.
    public let id: UUID
    /// The name the remote advertises.
    public let name: String
    /// True while the user holds the remote's button down, which lets them point at their remote
    /// when several are nearby. Requires protocol 2.2; always false with firmware 2.1.x.
    public let isButtonHeld: Bool
    /// Received signal strength, in dBm. Higher is closer.
    public let signalStrength: Int

    package init(id: UUID, name: String, isButtonHeld: Bool, signalStrength: Int) {
        self.id = id
        self.name = name
        self.isButtonHeld = isButtonHeld
        self.signalStrength = signalStrength
    }
}
