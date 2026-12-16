import SwiftUI
import XRCKit

// The code samples of README.md and the DocC articles, compiled to keep them correct.

struct QuickStartContentView: View {
    let remote: XRCRemote
    @State private var presses = 0

    var body: some View {
        VStack(spacing: 16) {
            Text(remote.selection?.name ?? "No remote")
            Text(remote.connectionState.description)
            Text("Presses: \(presses)")
            Button("Vibrate") { Task { try? await remote.vibrate() } }
        }
        .task {
            for await event in remote.events() where event.kind == .buttonPressed {
                presses += 1
            }
        }
    }
}

struct GettingStartedView: View {
    @State private var remote = XRCRemote()
    @State private var nearby: [XRCNearbyRemote] = []

    var body: some View {
        VStack {
            Button("Choose a remote") {
                Task {
                    do throws(XRCError) {
                        try await remote.select()
                    } catch .selectionCancelled {
                        // The user closed the picker; the previous selection, if any, is kept.
                    } catch {
                        print(error)
                    }
                }
            }
            switch remote.connectionState {
            case .connected: Text("Connected to \(remote.selection?.name ?? "")")
            case .connecting, .waitingForRemote: Text("Looking for your remote…")
            default: Text("No remote")
            }
            ForEach(nearby) { candidate in
                Button(candidate.name) {
                    Task { try? await remote.select(candidate) }
                }
            }
        }
        .task { remote.start() }
        .task {
            for await event in remote.events() {
                switch event.kind {
                case .buttonPressed: next()
                case .tap: next()
                default: break
                }
            }
        }
        .task {
            for await remotes in remote.nearbyRemotes() {
                nearby = remotes
            }
        }
        .task {
            for await event in remote.events(maximumAge: .milliseconds(300)) { _ = event }
        }
        .task {
            for await event in remote.events(taps: .immediate) {
                if event.kind == .tap || event.kind == .doubleTap { arm() }
            }
        }
    }

    private func next() {}
    private func arm() {}

    private func vibrations() async throws {
        try await remote.vibrate()
        try await remote.vibrate(.short)
        try await remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(400)))
    }
}

/// FirmwareCompatibility.md, EventsAndTiming.md and ChoosingARemote.md.
@MainActor
enum CompatibilitySnippets {
    static func describe(_ remote: XRCRemote) {
        if let device = remote.device {
            print(device.firmwareVersion ?? "unknown version", device.support)
            if device.capabilities.supports(.screenText) { print("screen") }
            if device.isUpdateRecommended { print("update recommended") }
        }
    }

    static func consume(_ remote: XRCRemote, next: () -> Void, previous: () -> Void) async {
        for await event in remote.events() {
            switch event.kind {
            case .buttonPressed: next()
            case .doubleTap: previous()
            default: break
            }
        }
    }

    static func timing(_ event: XRCEvent) -> String {
        if let time = event.occurredAt { return "± \(time.uncertainty)" }
        if let sequence = event.sequence, sequence.missedBefore > 0 { return "missed \(sequence.missedBefore)" }
        return "received \(event.receivedAt)"
    }

    static func twoRemotes() -> (XRCRemote, XRCRemote) {
        var left = XRCConfiguration()
        left.selectionKey = "left"
        var right = XRCConfiguration()
        right.selectionKey = "right"
        let leftRemote = XRCRemote(configuration: left)
        let rightRemote = XRCRemote(configuration: right)
        return (leftRemote, rightRemote)
    }

    static func identify(_ remote: XRCRemote) async throws(XRCError) {
        try await remote.identify()
        if remote.lastDisconnection?.reason == .connectionLost { print("lost") }
        _ = remote.isMagnetDetected
    }
}

/// UsingHaptics.md and the README's haptics section, in the article's order.
@MainActor
public enum HapticsSnippets {
    // 1. A simple vibration.
    static func simple(_ remote: XRCRemote) async throws(XRCError) {
        try await remote.vibrate()
        try await remote.vibrate(.short)
        try await remote.vibrate(.long)
    }

    // 2. Strength and duration.
    static func strengthAndDuration(_ remote: XRCRemote, sliderValue: Int) async throws(XRCError) {
        let vibration = try XRCVibration(strength: .strong, duration: .milliseconds(400))
        try await remote.vibrate(vibration)
        let duration = XRCVibration.playableDuration(nearestTo: .milliseconds(sliderValue))
        try await remote.vibrate(XRCVibration(strength: .medium, duration: duration))
    }

    // 3. A predefined pattern.
    static func predefined(_ remote: XRCRemote) async throws(XRCError) -> [XRCHapticPattern] {
        try await remote.haptics.play(.confirmation)
        try await remote.haptics.play(.doublePulse)
        let playable = XRCHapticPattern.predefined.filter { remote.haptics.supports($0) }
        return playable
    }

    // 4. A custom pattern.
    public static func custom() throws(XRCError) -> (two: XRCHapticPattern, knock: XRCHapticPattern) {
        let two = try XRCHapticPattern([
            .vibrate(.strong, for: .milliseconds(400)),
            .vibrate(.light, for: .milliseconds(100)),
            .vibrate(.strong, for: .milliseconds(100)),
        ], name: "Two")
        let knock = try XRCHapticPattern(effects: [
            .effect(.strongClick), .wait(.milliseconds(150)),
            .effect(.strongClick), .wait(.milliseconds(400)),
            .effect(.softBump),
        ], name: "Knock")
        return (two, knock)
    }

    // 5. Follow the playback.
    static func follow(_ remote: XRCRemote) async throws(XRCError) {
        let playback = try await remote.haptics.play(.countdown)
        print(playback.expectedDuration)
        if let finished = try await remote.haptics.waitUntilFinished(), let end = finished.end {
            print(end)
        }
    }

    // 6. Errors.
    public static func play(_ pattern: XRCHapticPattern, on remote: XRCRemote) async -> String {
        do throws(XRCError) {
            try await remote.haptics.play(pattern)
            return "played"
        } catch .busy {
            return "busy"
        } catch .unsupported(let feature) {
            return "unsupported: \(feature)"
        } catch .cancelled {
            return "cancelled"
        } catch {
            return error.description
        }
    }

    // 7. What the remote can do.
    public static func capabilities(_ remote: XRCRemote) -> [Bool] {
        let capabilities = remote.haptics.capabilities
        return [capabilities.vibrations, capabilities.effects, capabilities.silentPauses,
                capabilities.reportsPlaybackEnd, capabilities.finalPulse != nil]
    }

    // 8. Interruptions: a playback ends on XRCKit's side; its end says how.
    static func describe(_ end: XRCHapticPlayback.End) -> String {
        switch end {
        case .reported: "reported by the remote"
        case .estimated: "estimated"
        case .notReported: "no report before the time limit; the motor may still have been running"
        case .connectionEnded: "connection ended"
        @unknown default: end.description
        }
    }

    // README.
    static func readme(_ remote: XRCRemote) async throws(XRCError) {
        try await remote.vibrate(.short)
        try await remote.haptics.play(.doublePulse)
        let code = try XRCHapticPattern([
            .vibrate(.strong, for: .milliseconds(400)),
            .vibrate(.light, for: .milliseconds(100)),
            .vibrate(.strong, for: .milliseconds(100)),
        ])
        try await remote.haptics.play(code)
        try await remote.haptics.waitUntilFinished()
    }
}
