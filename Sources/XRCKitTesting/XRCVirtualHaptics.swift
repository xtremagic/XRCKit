import Foundation
import Observation
import XRCKit

/// A haptic playback a virtual remote received, as its firmware decodes it.
///
/// It describes what the remote was asked to play and for how long, not what a hand would feel: the
/// simulator doesn't model the motor.
public struct XRCVirtualHapticPlayback: Identifiable, Hashable, Sendable {
    /// A vibration step (Free Haptic): strength 0 (weakest) to 3, and duration.
    public struct Step: Hashable, Sendable {
        public let strength: Int
        public let duration: Duration

        public init(strength: Int, duration: Duration) {
            self.strength = strength
            self.duration = duration
        }
    }

    /// A slot of the haptic chip's sequencer: a library effect or a wait.
    public enum Slot: Hashable, Sendable {
        case effect(Int)
        case wait(Duration)
    }

    /// What was played.
    public enum Content: Hashable, Sendable {
        /// Vibration steps, as written (the firmware adds a weak 20 ms step after the last one).
        case vibration([Step])
        /// The sequencer's slots when Play arrived.
        case effects([Slot])
    }

    /// How long the playback lasts, and how that is known.
    public enum Length: Hashable, Sendable {
        /// Exact from the bytes: vibration steps and the firmware's final step.
        case known(Duration)
        /// Estimated: some library effects have no documented length; the simulator counts
        /// ``XRCVirtualRemote/undocumentedEffectDuration`` for each.
        case estimated(Duration)
        /// Never ends (effect 118 of the chip's library on firmware 2.1.x).
        case endless

        /// The duration, when there is one.
        public var duration: Duration? {
            switch self {
            case .known(let duration), .estimated(let duration): duration
            case .endless: nil
            }
        }
    }

    /// How the playback ended.
    public enum End: Hashable, Sendable {
        /// It played to its end, and the remote reported it if its firmware does.
        case finished
        /// The connection ended, or the remote was turned off or restarted, while it played.
        case interrupted
    }

    public let id: Int
    public let content: Content
    public let length: Length
    /// When the remote received the command, on the simulator's clock.
    public let startedAt: ContinuousClock.Instant
    /// When it ended; `nil` while it plays.
    public internal(set) var endedAt: ContinuousClock.Instant?
    public internal(set) var end: End?
}

/// A command a virtual remote refused or ignored, for tests about errors.
public struct XRCVirtualRefusal: Hashable, Sendable {
    /// The command, in words.
    public let command: String
    /// The error the app received.
    public let error: XRCError
}
