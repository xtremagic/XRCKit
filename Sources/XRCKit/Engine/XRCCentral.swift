import Foundation

/// The Bluetooth layer seen by the engine. `package`: tests provide their own implementation; apps and
/// other packages can't see it.
@MainActor
package protocol XRCCentral: AnyObject {
    var onEvent: (@MainActor (XRCCentralEvent) -> Void)? { get set }
    /// Starts using Bluetooth (may show the permission prompt in CoreBluetooth mode).
    func activate()
    /// Stops using Bluetooth until the next ``activate()``: releases the system's Bluetooth manager. Its
    /// connections end without a disconnection event, its pending operations fail, and nothing it reports
    /// later is delivered. Does nothing if not active.
    func deactivate()
    /// Whether the app holds the Bluetooth permission granted at the system prompt, which covers every
    /// accessory, rather than only the access AccessorySetupKit grants to chosen accessories.
    /// AccessorySetupKit doesn't show its picker while a Bluetooth manager with this permission is active.
    var holdsGlobalPermission: Bool { get }
    func startScan()
    func stopScan()
    /// Requests a connection by identifier. Like Core Bluetooth, it doesn't time out: it completes when the
    /// remote is reachable, or reports a failure.
    func connect(_ id: UUID)
    /// Cancels a connection or a pending connection. A connected remote is then reported as disconnected.
    func cancelConnection(_ id: UUID)
    func read(_ attribute: UUID, on id: UUID) async throws(XRCError) -> Data
    func write(_ data: Data, to attribute: UUID, on id: UUID) async throws(XRCError)
    /// The longest value one write can carry in a single Bluetooth packet on this connection (ATT MTU − 3).
    func maximumWriteLength(on id: UUID) -> Int
    func setNotifications(_ enabled: Bool, for attribute: UUID, on id: UUID) async throws(XRCError)
}

package enum XRCCentralEvent: Sendable {
    case availabilityChanged(XRCAvailability)
    case discovered(id: UUID, name: String, isButtonHeld: Bool, signalStrength: Int)
    /// Connected, and the attributes of the remote have been discovered.
    case connected(id: UUID, attributes: Set<UUID>)
    case connectionFailed(id: UUID)
    case disconnected(id: UUID)
    /// A notification. `receivedAt` is taken as soon as Bluetooth delivers it to XRCKit.
    case valueUpdated(id: UUID, attribute: UUID, value: Data, receivedAt: ContinuousClock.Instant)
}

/// System accessory picker (AccessorySetupKit) or a test double.
@MainActor
package protocol XRCPicker: AnyObject {
    /// Called with the remotes the system still lists for this app, after activation.
    var onKnownRemotes: (@MainActor ([XRCRemoteIdentity]) -> Void)? { get set }
    /// Called when the user removes a remote outside the app (Settings).
    var onRemoval: (@MainActor (UUID) -> Void)? { get set }
    func activate()
    func pick() async throws(XRCError) -> XRCRemoteIdentity
    func remove(_ id: UUID) async
}

/// Where the selection is remembered between launches.
@MainActor
package protocol XRCSelectionStore: AnyObject {
    var selection: XRCRemoteIdentity? { get set }
    /// The app disconnected the selected remote with ``XRCRemote/disconnect()``: XRCKit doesn't connect to it
    /// automatically until ``XRCRemote/start()`` or a new selection. False without a selection; forgotten with it.
    var isDisconnectedOnRequest: Bool { get set }
}

/// The Bluetooth layer, picker and store used by an ``XRCRemote``.
@MainActor
package struct XRCBackend {
    package var central: any XRCCentral
    package var picker: (any XRCPicker)?
    package var store: any XRCSelectionStore
    /// The time of event streams: tap windows and event ages.
    package var clock: any EventClock

    package init(central: any XRCCentral, picker: (any XRCPicker)?, store: any XRCSelectionStore,
                 clock: any EventClock = SystemEventClock()) {
        self.central = central
        self.picker = picker
        self.store = store
        self.clock = clock
    }
}
