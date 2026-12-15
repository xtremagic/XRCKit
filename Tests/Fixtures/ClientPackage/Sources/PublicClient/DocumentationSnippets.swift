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
            for await event in remote.events() where event == .buttonPressed {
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
                switch event {
                case .buttonPressed: next()
                case .buttonReleased: break
                @unknown default: break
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
    }

    private func next() {}

    private func vibrations() async throws {
        try await remote.vibrate()
        try await remote.vibrate(.short)
        try await remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(400)))
    }
}
