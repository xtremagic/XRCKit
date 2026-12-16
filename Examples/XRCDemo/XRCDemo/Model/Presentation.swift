import SwiftUI
import XRCKit

// User-facing names, symbols and colors for XRCKit values. XRCKit's own `description`s are written for
// logs; an app chooses its own wording.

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
        case .notStarted: "XRCDemo uses Bluetooth only when you choose or connect a remote."
        case .unsupported: "This device can't use Bluetooth LE. The Simulator has no Bluetooth."
        case .unauthorized: "Allow Bluetooth for XRCDemo in Settings."
        case .poweredOff: "Turn Bluetooth on in Control Center or Settings."
        case .poweredOn: nil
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

extension XRCConnectionState {
    var title: String {
        switch self {
        case .noSelection: "No remote"
        case .idle: "Not connected"
        case .waitingForRemote: "Waiting for remote"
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

    /// What the mode does, for developers comparing them.
    var summary: String {
        switch self {
        case .exclusive:
            "One event per gesture. A double tap arrives alone, at once. A tap arrives about 350 ms after it is received, once it can't be the start of a double tap."
        case .immediate:
            "Taps arrive at once, as the remote reports them. With firmware 2.1, a double tap comes after a tap for its first touch."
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

extension XRCVibration.Strength {
    var title: String {
        switch self {
        case .light: "Light"
        case .medium: "Medium"
        case .strong: "Strong"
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
        case .motion: .teal
        default: .secondary
        }
    }
}
