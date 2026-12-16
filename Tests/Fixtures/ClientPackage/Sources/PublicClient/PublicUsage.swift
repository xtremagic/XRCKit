import XRCKit

/// Uses only XRCKit's public API, as an app would. Compiling this target checks that the public API is
/// usable from another module without SPI, and that clients handle future enum cases.
@MainActor
public enum PublicUsage {
    public static func label(for state: XRCConnectionState) -> String {
        switch state {
        case .connected: "Connected"
        case .connecting, .waitingForRemote: "Looking for your remote"
        default: "Not connected"
        }
    }

    public static func label(for event: XRCEvent.Kind) -> String {
        switch event {
        case .buttonPressed: "Down"
        case .buttonReleased: "Up"
        default: "Other"
        }
    }

    public static func label(for mode: XRCTapMode) -> String {
        switch mode {
        case .exclusive: "One event per gesture"
        case .immediate: "As reported"
        @unknown default: mode.description
        }
    }

    public static func message(for error: XRCError) -> String {
        switch error {
        case .notConnected: "Connect your remote first."
        case .unsupported(let feature): "Your remote doesn't support \(feature)."
        case .incompatibleFirmware: "Update your remote's firmware or this app."
        case .bluetoothUnavailable(let availability): "Bluetooth: \(availability)"
        default: error.description
        }
    }

    /// Typed throws: the error is an `XRCError` without casting.
    public static func buzz(_ remote: XRCRemote) async -> String? {
        do {
            try await remote.vibrate(.short)
            return nil
        } catch {
            return message(for: error)
        }
    }

    /// A card on the remote's screen, built from the app's own model.
    public static func show(rank: String, of suit: XRCCardSuit, on remote: XRCRemote) async -> String? {
        do {
            try await remote.showText(XRCScreenText([.text(rank), .suit(suit)]))
            return nil
        } catch .superseded {
            return nil
        } catch {
            return message(for: error)
        }
    }

    public static func describe(_ element: XRCScreenText.Element) -> String {
        switch element {
        case .text(let string): string
        case .suit(let suit): suit.description
        case .lineBreak: "line break"
        @unknown default: "?"
        }
    }

    /// Converted text from the user: explicit, and checked after conversion.
    public static func screenText(from userInput: String) -> XRCScreenText? {
        try? XRCScreenText(converting: userInput)
    }

    public static func makeRemote() -> XRCRemote {
        var configuration = XRCConfiguration()
        configuration.selectionMode = .coreBluetooth
        return XRCRemote(configuration: configuration)
    }
}
