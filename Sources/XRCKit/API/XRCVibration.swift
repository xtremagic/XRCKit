import Foundation

/// A simple vibration of the remote.
public struct XRCVibration: Hashable, Sendable {
    /// How strong the vibration is.
    public enum Strength: Hashable, Sendable, CaseIterable {
        case light, medium, strong
    }

    /// The shortest vibration accepted.
    public static let minimumDuration: Duration = .milliseconds(20)
    /// The longest vibration accepted.
    public static let maximumDuration: Duration = .seconds(2)

    public let strength: Strength
    public let duration: Duration

    /// Creates a vibration.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if `duration` is outside
    ///   ``minimumDuration``...``maximumDuration``.
    public init(strength: Strength = .medium, duration: Duration = .milliseconds(200)) throws(XRCError) {
        guard duration >= Self.minimumDuration, duration <= Self.maximumDuration else {
            throw .invalidArgument("duration must be between 20 ms and 2 s")
        }
        self.strength = strength
        self.duration = duration
    }

    private init(unchecked strength: Strength, _ duration: Duration) {
        self.strength = strength
        self.duration = duration
    }

    /// Medium, 80 ms.
    public static let short = XRCVibration(unchecked: .medium, .milliseconds(80))
    /// Medium, 200 ms.
    public static let standard = XRCVibration(unchecked: .medium, .milliseconds(200))
    /// Strong, 600 ms.
    public static let long = XRCVibration(unchecked: .strong, .milliseconds(600))

    /// Duration in whole milliseconds, as sent to the remote.
    var milliseconds: Int {
        let parts = duration.components
        return Int(parts.seconds) * 1000 + Int(parts.attoseconds / 1_000_000_000_000_000)
    }
}

extension XRCVibration {
    /// Free Haptic steps (2.1.x and 2.2): strength 1–3, duration rounded to the nearest 20 ms.
    var encoded: Data {
        let level: UInt8 = switch strength {
        case .light: 1
        case .medium: 2
        case .strong: 3
        }
        return FreeHapticCodec.encode(level: level, milliseconds: milliseconds)
    }
}
