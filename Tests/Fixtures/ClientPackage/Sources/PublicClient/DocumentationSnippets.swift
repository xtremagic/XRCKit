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

// Using Screen Images, in the article's order.
public enum ScreenImageSnippets {
    #if canImport(UIKit)
    // 1. Send an image in a few lines.
    static func send(_ remote: XRCRemote) async throws(XRCError) {
        let image = try XRCScreenImage(UIImage(named: "Logo")!)
        try await remote.screen.show(image)
        try await remote.screen.clear()
    }

    // 3. A symbol, lit by its shape.
    static func symbol() throws(XRCError) -> XRCScreenImage {
        let spade = UIImage(systemName: "suit.spade.fill",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 120))!
        return try XRCScreenImage(spade, layout: .init(transparency: .shape))
    }
    #endif

    // 2. A photo, away from the main actor.
    public static func photo(_ photoData: Data, on remote: XRCRemote) async throws(XRCError) {
        let image = try await XRCScreenImage.converting(imageData: photoData, conversion: .photo)
        try await remote.screen.show(image)
    }

    // 4. Placement and conversion.
    public static func placed(_ cgImage: CGImage) throws(XRCError) -> XRCScreenImage {
        try XRCScreenImage(cgImage, layout: .init(scaling: .fill), conversion: .photo)
    }

    // 5. Adjust and preview.
    public static func adjust(_ photoData: Data) async throws(XRCError) -> (XRCScreenImage, CGImage) {
        let source = try await XRCScreenImageSource.preparing(imageData: photoData, layout: .init(scaling: .fill))
        var conversion = XRCScreenImageSource.Conversion.photo
        conversion.threshold = 0.45
        let image = try source.image(conversion)
        let preview = image.makeCGImage()
        return (image, preview)
    }

    // 6. Pixels.
    public static func pixels(bitmapData: Data) throws(XRCError) -> [XRCScreenImage] {
        let frame = XRCScreenImage { x, y in
            x == 0 || y == 0 || x == XRCScreenImage.width - 1 || y == XRCScreenImage.height - 1
        }
        var image = XRCScreenImage()
        image[64, 32] = true
        let fromFile = try XRCScreenImage(bitmap: bitmapData)
        return [frame, image, fromFile]
    }

    // 7. Errors.
    public static func show(_ image: XRCScreenImage, on remote: XRCRemote) async -> String {
        do throws(XRCError) {
            try await remote.screen.show(image)
            return "Shown"
        } catch .superseded {
            return "Replaced by a newer request"
        } catch .unsupported(.screenImage) {
            return "No images on this remote"
        } catch {
            return error.description
        }
    }

    // README.
    static func readme(_ remote: XRCRemote, data: Data) async throws(XRCError) {
        try await remote.screen.show(XRCScreenText("A♠"))
        let photo = try await XRCScreenImage.converting(imageData: data, conversion: .photo)
        try await remote.screen.show(photo)
        try await remote.screen.clear()
    }
}

/// The transfer's progress, as the article shows it.
struct TransferProgress: View {
    let remote: XRCRemote

    var body: some View {
        if let transfer = remote.screen.transfer {
            ProgressView(value: transfer.progress)
        }
    }
}

// Detecting Turns.

@MainActor
func detectingTurns(_ remote: XRCRemote, nextCard: () -> Void, previousCard: () -> Void, reveal: () -> Void) async {
    for await turn in remote.motion.turns() {
        switch (turn.size, turn.direction) {
        case (.quarter, .clockwise): nextCard()
        case (.quarter, .counterclockwise): previousCard()
        case (.half, _): reveal()
        default: break
        }
    }
    var settings = XRCTurnSettings.standard
    settings.minimumAngle = 75
    for await turn in remote.motion.turns(settings: settings) { _ = turn }
}

@MainActor @Observable
final class TurnDial {
    private(set) var angle = 0.0                      // degrees since 0°, positive clockwise
    @ObservationIgnored private var tracker = XRCRotationTracker()
    @ObservationIgnored private var zeroed = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    func start(_ motion: XRCMotion) {
        let accelerations = motion.accelerations()
        let rotations = motion.rotationRates()
        tasks = [
            Task { for await sample in accelerations { self.tracker.acceleration(sample) } },
            Task { for await sample in rotations { self.update(sample) } },
        ]
    }

    func stop() {
        for task in tasks { task.cancel() }   // the sensors go off with the last stream
        tasks = []
    }

    private func update(_ sample: XRCMotionSample) {
        tracker.rotationRate(sample)
        if tracker.isCalibrated, !zeroed {      // still for a second: 0° is here
            tracker.reset()
            zeroed = true
        }
        angle = tracker.angle
    }
}
