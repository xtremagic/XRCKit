#if os(iOS)
import SwiftUI
import XRCKit

// User-facing names, symbols and colors for XRCKit values. XRCKit's own `description`s are written for
// logs; an app chooses its own wording.

/// The app's name as people see it, for texts that speak of the app.
let appName: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
    ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "The app"

extension XRCAvailability {
    var title: String {
        switch self {
        case .notStarted: "Not used yet"
        case .unsupported: "Unavailable"
        case .unauthorized: "Not allowed"
        case .poweredOff: "Off"
        case .poweredOn: "On"
        }
    }

    var explanation: String? {
        switch self {
        case .notStarted: "\(appName) uses Bluetooth only once you choose a remote."
        case .unsupported: "Bluetooth isn't available on this device or in the Simulator."
        case .unauthorized: "Allow Bluetooth for \(appName) in Settings."
        case .poweredOff: "Turn Bluetooth on in Control Center or Settings."
        case .poweredOn: nil
        }
    }

    /// In virtual mode: the simulator's Bluetooth, set in the Virtual Remote panel.
    var virtualExplanation: String? {
        switch self {
        case .notStarted: "The virtual remote starts when you choose or connect it."
        case .poweredOn: nil
        default: "Change the simulated Bluetooth in the Virtual Remote panel."
        }
    }

    var symbol: String {
        switch self {
        case .poweredOn: "checkmark.circle.fill"
        case .notStarted: "circle.dashed"
        default: "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .poweredOn: .green
        case .notStarted: .secondary
        default: .orange
        }
    }
}

/// What the Remote tab shows: XRCKit's connection state, with Bluetooth's state when it prevents the
/// connection.
enum RemoteStatus: Equatable {
    case connected
    case connecting
    case waitingForRemote
    case bluetoothOff
    case bluetoothNotAllowed
    case disconnected
    case noRemoteSelected

    @MainActor init(_ remote: XRCRemote) {
        guard remote.selection != nil else { self = .noRemoteSelected; return }
        switch remote.connectionState {
        case .connected: self = .connected
        case .idle, .noSelection: self = .disconnected
        default:
            switch remote.availability {
            case .poweredOff: self = .bluetoothOff
            case .unauthorized, .unsupported: self = .bluetoothNotAllowed
            default: self = remote.connectionState == .waitingForRemote ? .waitingForRemote : .connecting
            }
        }
    }

    var title: String {
        switch self {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .waitingForRemote: "Waiting for your XRC"
        case .bluetoothOff: "Bluetooth Off"
        case .bluetoothNotAllowed: "Bluetooth Not Allowed"
        case .disconnected: "Disconnected"
        case .noRemoteSelected: "No Remote Selected"
        }
    }

    var symbol: String {
        switch self {
        case .connected: "checkmark.circle.fill"
        case .connecting, .waitingForRemote: "antenna.radiowaves.left.and.right"
        case .bluetoothOff, .bluetoothNotAllowed: "antenna.radiowaves.left.and.right.slash"
        case .disconnected: "pause.circle"
        case .noRemoteSelected: "circle.dashed"
        }
    }

    var tint: Color {
        switch self {
        case .connected: .green
        case .connecting, .waitingForRemote: .orange
        case .bluetoothOff, .bluetoothNotAllowed: .red
        case .disconnected, .noRemoteSelected: .secondary
        }
    }
}

extension XRCConnectionState {
    var title: String {
        switch self {
        case .noSelection: "No remote selected"
        case .idle: "Disconnected"
        case .waitingForRemote: "Waiting for your XRC"
        case .connecting: "Connecting"
        case .connected: "Connected"
        @unknown default: description.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .connected: "checkmark.circle.fill"
        case .connecting, .waitingForRemote: "antenna.radiowaves.left.and.right"
        case .idle: "pause.circle"
        default: "circle.dashed"
        }
    }

    var tint: Color {
        switch self {
        case .connected: .green
        case .connecting, .waitingForRemote: .orange
        default: .secondary
        }
    }

    /// True while XRCKit is trying to reach, or is connected to, the selected remote.
    var isActive: Bool {
        switch self {
        case .waitingForRemote, .connecting, .connected: true
        default: false
        }
    }
}

extension XRCFirmwareSupport {
    var title: String {
        switch self {
        case .verified: "Verified"
        case .assumedCompatible: "Assumed compatible"
        case .unsupported: "Unsupported"
        @unknown default: description.capitalized
        }
    }
}

extension XRCFeature {
    var title: String {
        switch self {
        case .button: "Button"
        case .magnet: "Magnet"
        case .tap: "Tap"
        case .doubleTap: "Double tap"
        case .vibration: "Vibration"
        case .vibrationPauses: "Vibration pauses"
        case .hapticEffects: "Haptic effects"
        case .screenText: "Screen text"
        case .screenImage: "Screen image"
        case .accelerometer: "Accelerometer"
        case .gyroscope: "Gyroscope"
        case .eventSequence: "Event numbering"
        case .eventTimestamps: "Event timestamps"
        @unknown default: description.capitalized
        }
    }
}

extension XRCTapMode {
    var title: String {
        switch self {
        case .exclusive: "Exclusive"
        case .immediate: "Immediate"
        @unknown default: description.capitalized
        }
    }

    /// What the mode does, for the log.
    var summary: String {
        switch self {
        case .exclusive:
            "A tap waits about 350 ms for a possible double tap. A double tap arrives alone."
        case .immediate:
            "Taps arrive at once. With firmware 2.1, a double tap follows a tap."
        @unknown default:
            description
        }
    }
}

extension XRCEvent.Kind {
    var title: String {
        switch self {
        case .buttonPressed: "Button pressed"
        case .buttonReleased: "Button released"
        case .magnetDetected: "Magnet detected"
        case .magnetRemoved: "Magnet removed"
        case .tap: "Tap"
        case .doubleTap: "Double tap"
        @unknown default: description.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .buttonPressed: "circle.inset.filled"
        case .buttonReleased: "circle"
        case .magnetDetected: "sensor.fill"
        case .magnetRemoved: "sensor"
        case .tap: "hand.tap"
        case .doubleTap: "hand.tap.fill"
        @unknown default: "questionmark.circle"
        }
    }
}

extension XRCScreenText {
    /// The text in quotes, line breaks shown as ⏎, for the log.
    var logDescription: String {
        isBlank ? "(blank)" : "\u{201C}" + description.replacingOccurrences(of: "\n", with: "⏎") + "\u{201D}"
    }
}

extension XRCScreenImage {
    var logDescription: String {
        isBlank ? "blank image" : "image, \(litPixelCount) of \(XRCScreenImage.pixelCount) pixels lit"
    }
}

extension XRCScreenContent {
    var logDescription: String {
        switch self {
        case .text(let text): "Text \(text.logDescription)"
        case .image(let image): image.logDescription.prefix(1).uppercased() + image.logDescription.dropFirst()
        @unknown default: "Unknown content"
        }
    }
}

extension XRCVibration.Strength {
    var title: String {
        switch self {
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
        }
    }
}

extension XRCHapticPlayback.End {
    var title: String {
        switch self {
        case .reported: "End reported by the remote"
        case .estimated: "End estimated by XRCKit"
        case .notReported: "End not reported in time"
        case .connectionEnded: "Connection ended first"
        @unknown default: description.capitalized
        }
    }

    var explanation: String {
        switch self {
        case .reported:
            "The remote reported the end."
        case .estimated:
            "This remote doesn't report the end. It was estimated from the expected length."
        case .notReported:
            "The remote didn't report the end in time. It may still have been vibrating."
        case .connectionEnded:
            "The connection ended during playback. The remote may have finished on its own."
        @unknown default:
            description
        }
    }

    var symbol: String {
        switch self {
        case .reported: "checkmark.circle"
        case .estimated: "clock"
        case .notReported: "exclamationmark.triangle"
        default: "link.badge.plus"
        }
    }
}

extension XRCHapticPlayback.Version {
    var title: String {
        switch self {
        case .vibrationSteps: "vibration steps"
        case .effects: "library effects"
        @unknown default: description
        }
    }
}

extension XRCHapticDuration {
    /// "240 ms" for a nominal duration, "at least 120 ms" otherwise; never "measured".
    var title: String {
        switch self {
        case .nominal(let duration): "\(duration.milliseconds) ms"
        case .atLeast(let duration): duration == .zero ? "unknown length" : "at least \(duration.milliseconds) ms"
        @unknown default: description
        }
    }
}

extension XRCHapticEffect.Category {
    var title: String {
        switch self {
        case .clicks: "Clicks"
        case .buzzes: "Buzzes and Alerts"
        case .pulses: "Pulses"
        case .transitions: "Transitions"
        case .ramps: "Ramps"
        case .hums: "Hums"
        @unknown default: description.capitalized
        }
    }
}

extension XRCError {
    /// The error, with what it means for haptics.
    var hapticExplanation: String {
        switch self {
        case .busy:
            "\(description) \(appName) queues nothing: try again in a moment."
        case .unsupported(.vibrationPauses):
            "This remote has no silent level, so it can't play pauses. Use library effects with waits instead."
        default:
            description
        }
    }
}

extension LogEntry.Category {
    var symbol: String {
        switch self {
        case .event: "dot.radiowaves.left.and.right"
        case .connection: "link"
        case .bluetooth: "antenna.radiowaves.left.and.right"
        case .device: "cpu"
        case .command: "paperplane"
        case .haptics: "waveform"
        case .motion: "gyroscope"
        case .failure: "exclamationmark.triangle"
        case .app: "iphone"
        }
    }

    var tint: Color {
        switch self {
        case .event: .accentColor
        case .failure: .red
        case .command: .purple
        case .haptics: .pink
        case .motion: .teal
        default: .secondary
        }
    }
}
#endif
