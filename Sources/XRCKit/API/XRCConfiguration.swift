/// How the user discovers and chooses a remote.
///
/// Whatever the mode, XRCKit never connects to a remote the user didn't choose.
public enum XRCSelectionMode: Hashable, Sendable, CustomStringConvertible {
    /// AccessorySetupKit if the app declares it in its Info.plist (`NSAccessorySetupKitSupports`
    /// containing `Bluetooth`), CoreBluetooth otherwise. Resolved once, when ``XRCRemote`` is created.
    case automatic
    /// The system accessory picker (iOS 18+). No Bluetooth permission prompt.
    /// Use ``XRCRemote/select()``.
    case accessorySetupKit
    /// The app shows its own list of nearby remotes. Required for apps that also use other Bluetooth
    /// devices. Use ``XRCRemote/nearbyRemotes()`` and ``XRCRemote/select(_:)``.
    case coreBluetooth

    public var description: String {
        switch self {
        case .automatic: "automatic"
        case .accessorySetupKit: "AccessorySetupKit"
        case .coreBluetooth: "CoreBluetooth"
        }
    }
}

/// Options for ``XRCRemote``.
public struct XRCConfiguration: Sendable {
    /// How remotes are discovered and chosen. Default: ``XRCSelectionMode/automatic``.
    public var selectionMode: XRCSelectionMode = .automatic
    /// Connects to the remembered remote as soon as the ``XRCRemote`` is created, as if the app called
    /// ``XRCRemote/start()``, unless the app disconnected it with ``XRCRemote/disconnect()``. Only the remote
    /// the user chose is connected: without a selection nothing happens, and the system picker is never shown.
    /// Set it to false to connect only when the app calls ``XRCRemote/start()``. Default: true.
    public var connectsAutomatically = true
    /// Opts into Core Bluetooth state restoration, so that the system can relaunch the app for a
    /// Bluetooth event after it was terminated in the background. Requires the `bluetooth-central`
    /// background mode. This is not a guarantee of permanent background operation. Only one ``XRCRemote``
    /// per app can use it: the system requires a unique identifier, so other instances run without
    /// restoration. Default: false.
    public var restoresConnectionInBackground = false
    /// Where the selection is remembered between launches. Give each ``XRCRemote`` that stands for a
    /// different remote its own key, such as `"left"` and `"right"`, so that each remembers its own remote.
    /// Default: `nil`, the app's single remote.
    public var selectionKey: String?
    /// Writes diagnostic messages to the unified log (subsystem `XRCKit`). Messages contain states and
    /// error codes, never data received from the remote. Default: false.
    public var isLoggingEnabled = false

    public init() {}
}
