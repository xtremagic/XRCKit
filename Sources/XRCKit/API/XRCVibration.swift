import Foundation

/// A simple vibration of the remote: one strength, one duration.
///
/// For several steps, pauses or library effects, use ``XRCHapticPattern`` and ``XRCRemote/haptics``.
public struct XRCVibration: Hashable, Sendable {
    /// How strong the vibration is. There is no "off" strength: firmware 2.1.x has no silent level (see
    /// <doc:UsingHaptics>).
    public enum Strength: Hashable, Sendable, CaseIterable {
        case light, medium, strong

        /// The Free Haptic strength bits: 1–3.
        var level: UInt8 {
            switch self {
            case .light: 1
            case .medium: 2
            case .strong: 3
            }
        }
    }

    /// The shortest vibration accepted.
    public static let minimumDuration: Duration = .milliseconds(20)
    /// The longest vibration accepted.
    public static let maximumDuration: Duration = .seconds(2)
    /// Durations are multiples of this step.
    public static let durationStep: Duration = .milliseconds(20)

    public let strength: Strength
    public let duration: Duration

    /// Creates a vibration.
    /// - Throws: ``XRCError/invalidArgument(_:)`` if `duration` is outside
    ///   ``minimumDuration``...``maximumDuration`` or isn't a multiple of 20 ms. Nothing is rounded: use
    ///   ``playableDuration(nearestTo:)`` to round a duration yourself.
    public init(strength: Strength = .medium, duration: Duration = .milliseconds(200)) throws(XRCError) {
        let duration = duration.snappedToMilliseconds
        guard duration >= Self.minimumDuration, duration <= Self.maximumDuration else {
            throw .invalidArgument("duration must be between 20 ms and 2 s")
        }
        _ = try duration.wholeMilliseconds(multipleOf: 20, what: "a vibration")
        self.strength = strength
        self.duration = duration
    }

    private init(unchecked strength: Strength, _ duration: Duration) {
        self.strength = strength
        self.duration = duration
    }

    /// The duration a vibration can have closest to `duration`: rounded to the nearest 20 ms, and kept
    /// within ``minimumDuration``...``maximumDuration``.
    public static func playableDuration(nearestTo duration: Duration) -> Duration {
        let clamped = min(max(duration, minimumDuration), maximumDuration)
        let milliseconds = clamped / .milliseconds(1)
        return .milliseconds(Int((milliseconds / 20).rounded()) * 20)
    }

    /// Medium, 80 ms.
    public static let short = XRCVibration(unchecked: .medium, .milliseconds(80))
    /// Medium, 200 ms.
    public static let standard = XRCVibration(unchecked: .medium, .milliseconds(200))
    /// Strong, 600 ms.
    public static let long = XRCVibration(unchecked: .strong, .milliseconds(600))
}
