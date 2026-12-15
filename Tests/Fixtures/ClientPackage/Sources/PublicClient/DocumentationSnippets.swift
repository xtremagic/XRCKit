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
