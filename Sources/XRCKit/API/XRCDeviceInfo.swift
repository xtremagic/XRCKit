/// What XRCKit learned about the selected remote when it connected.
public struct XRCDeviceInfo: Hashable, Sendable {
    /// The firmware version the remote reports, such as `2.1.2`; `nil` when it doesn't report one.
    public let firmwareVersion: String?
    /// How far XRCKit supports this firmware.
    public let support: XRCFirmwareSupport
    /// What the remote can do with this firmware and this version of XRCKit.
    public let capabilities: XRCCapabilities
    /// True for firmware that XRCKit supports with weaker guarantees (2.1.x, see
    /// <doc:FirmwareCompatibility>): a newer firmware would be better. XRCKit doesn't know whether one is
    /// available; firmware is updated with the official XRC app.
    public let isUpdateRecommended: Bool
    /// The remote notifies the end of each haptic playback (Play Haptic), and XRCKit receives it.
    let reportsPlaybackEnd: Bool

    package init(firmwareVersion: String?, support: XRCFirmwareSupport, capabilities: XRCCapabilities,
                 isUpdateRecommended: Bool, reportsPlaybackEnd: Bool = false) {
        self.firmwareVersion = firmwareVersion
        self.support = support
        self.capabilities = capabilities
        self.isUpdateRecommended = isUpdateRecommended
        self.reportsPlaybackEnd = reportsPlaybackEnd
    }
}

/// How far XRCKit supports a remote's firmware.
///
/// New values may be added in a minor release: handle unknown values with `default` in a `switch`.
@nonexhaustive
public enum XRCFirmwareSupport: Hashable, Sendable, CustomStringConvertible {
    /// A firmware version XRCKit was checked against. See <doc:FirmwareCompatibility> for what was
    /// checked for each version.
    case verified
    /// A firmware of a supported protocol, but not this exact version, or one that doesn't report its
    /// version: expected to work, not checked.
    case assumedCompatible
    /// A firmware XRCKit can't use: unknown protocol, or a newer protocol than this version of XRCKit
    /// knows. The remote stays connected; commands throw ``XRCError/incompatibleFirmware`` and no event is
    /// delivered.
    case unsupported

    public var description: String {
        switch self {
        case .verified: "verified"
        case .assumedCompatible: "assumed compatible"
        case .unsupported: "unsupported"
        }
    }
}

/// The features a remote offers.
///
/// A feature is listed only when the firmware provides it and this version of XRCKit can use it; a
/// feature a newer firmware announces but XRCKit doesn't know is not listed.
public struct XRCCapabilities: Hashable, Sendable {
    /// The features available.
    public let features: Set<XRCFeature>

    package init(_ features: Set<XRCFeature>) {
        self.features = features
    }

    /// No feature.
    public static let none = XRCCapabilities([])

    /// True if the remote offers `feature`.
    public func supports(_ feature: XRCFeature) -> Bool { features.contains(feature) }
}

/// A feature of a remote.
///
/// New features may be added in a minor release: handle unknown values with `default` in a `switch`.
/// `allCases` lists the features this version of XRCKit knows, for example to show which ones a remote
/// lacks.
@nonexhaustive
public enum XRCFeature: Hashable, Sendable, CaseIterable, CustomStringConvertible {
    /// Button events and state.
    case button
    /// Magnet events and state (magnetic sensor).
    case magnet
    /// Tap events.
    case tap
    /// Double-tap events.
    case doubleTap
    /// Vibrations and vibration patterns (``XRCRemote/vibrate(_:)``, ``XRCHaptics``).
    case vibration
    /// Silent pauses in vibration patterns (``XRCHapticStep/pause(_:)``). Announced by the remote (protocol
    /// 2.2); firmware 2.1.x has no silent level.
    case vibrationPauses
    /// Effects of the remote's haptic chip library (``XRCHapticEffect``, specific to the current hardware).
    case hapticEffects
    /// Text on the remote's screen.
    case screenText
    /// Images on the remote's screen (128×64, monochrome).
    case screenImage
    /// Accelerometer readings.
    case accelerometer
    /// Gyroscope readings.
    case gyroscope
    /// Events numbered by the remote: lost and duplicated notifications are detected
    /// (``XRCEvent/sequence``).
    case eventSequence
    /// Events timestamped by the remote (``XRCEvent/occurredAt``).
    case eventTimestamps

    public var description: String {
        switch self {
        case .button: "button"
        case .magnet: "magnet"
        case .tap: "tap"
        case .doubleTap: "double tap"
        case .vibration: "vibration"
        case .vibrationPauses: "vibration pauses"
        case .hapticEffects: "haptic effects"
        case .screenText: "screen text"
        case .screenImage: "screen image"
        case .accelerometer: "accelerometer"
        case .gyroscope: "gyroscope"
        case .eventSequence: "event sequence"
        case .eventTimestamps: "event timestamps"
        }
    }
}
