#if os(iOS)
import Foundation
import Observation

/// The Connection Settings of the Remote tab, remembered in `UserDefaults`.
///
/// Read ``connectsAutomatically`` when you create the remote (`XRCConfiguration.connectsAutomatically`): a
/// change applies to the next remote, at the next launch. ``releasesRemoteInBackground`` applies at once.
@MainActor
@Observable
public final class XRCDashboardSettings {
    /// Connects to the remembered remote when the app starts. Default `true`.
    public var connectsAutomatically: Bool {
        didSet { defaults.set(connectsAutomatically, forKey: autoConnectKey) }
    }
    /// Lets go of the remote (`pause()`) while the app is in the background, and reconnects when it comes
    /// back (`resume()`). Default `true`.
    public var releasesRemoteInBackground: Bool {
        didSet { defaults.set(releasesRemoteInBackground, forKey: releaseKey) }
    }

    /// The app's own sentence at the end of the settings' explanation, if any.
    public let note: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let autoConnectKey: String
    @ObservationIgnored private let releaseKey: String

    /// - Parameters:
    ///   - defaults: Where the settings are remembered.
    ///   - keyPrefix: The start of their keys: `<prefix>.connectsAutomatically` and
    ///     `<prefix>.releasesRemoteInBackground`.
    ///   - note: A sentence added at the end of the settings' explanation, for what applies only to this app.
    public init(defaults: UserDefaults = .standard, keyPrefix: String, note: String? = nil) {
        self.defaults = defaults
        self.note = note
        autoConnectKey = "\(keyPrefix).connectsAutomatically"
        releaseKey = "\(keyPrefix).releasesRemoteInBackground"
        connectsAutomatically = defaults.object(forKey: autoConnectKey) as? Bool ?? true
        releasesRemoteInBackground = defaults.object(forKey: releaseKey) as? Bool ?? true
    }
}
#endif
