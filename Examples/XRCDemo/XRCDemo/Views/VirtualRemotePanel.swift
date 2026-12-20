import SwiftUI
import XRCKit
import XRCKitTesting

/// The Virtual Remote button of every tab in virtual mode.
struct VirtualRemoteButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Virtual", systemImage: "cube.transparent")
                .labelStyle(.titleAndIcon)
        }
        .tint(.purple)
        .accessibilityLabel("Virtual Remote")
        .accessibilityHint("Opens the controls of the simulated remote.")
    }
}

/// The virtual remote's controls: what a hand would do to a real remote, and what the remote shows.
///
/// Everything here acts on the ``XRCVirtualRemote``; the app's tabs see the results through XRCKit, as they
/// would with a real remote.
struct VirtualRemotePanel: View {
    let virtual: XRCVirtualRemote
    let simulator: XRCSimulator
    let remote: XRCRemote
    /// The tilt, in degrees, kept by the session while the panel is closed.
    @Binding var pitch: Double
    @Binding var roll: Double
    let close: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VirtualRemoteIllustration(virtual: virtual)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                inputsSection
                orientationSection
                vibrationSection
                screenSection
                linkSection
            }
            .listSectionSpacing(.compact)
            .contentMargins(.top, 0, for: .scrollContent)
            .navigationTitle("Virtual Remote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: close)
                }
            }
        }
    }

    // MARK: Inputs

    private var inputsSection: some View {
        Section {
            HStack(spacing: 8) {
                gestureButton("Tap", symbol: "hand.tap") { virtual.tap() }
                gestureButton("Double Tap", symbol: "hand.tap.fill") { virtual.doubleTap() }
                gestureButton("3 Taps", symbol: "3.circle") { virtual.taps(3) }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            Toggle("Hold Button", isOn: Binding(get: { virtual.isButtonPressed },
                                                set: { $0 ? virtual.pressButton() : virtual.releaseButton() }))
            Toggle("Magnet Nearby", isOn: Binding(get: { virtual.isMagnetPresent }, set: { virtual.setMagnet($0) }))
        } header: {
            Text("Inputs")
        } footer: {
            Text("Press the remote's button above, or hold it here. Like firmware 2.1.2, a double tap is reported as a tap, then a double tap.")
        }
    }

    private func gestureButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
    }

    // MARK: Orientation

    private var orientationSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.presets, id: \.title) { preset in
                        Button(preset.title) { set(pitch: preset.pitch, roll: preset.roll) }
                            .buttonStyle(.bordered)
                            .font(.caption.weight(.medium))
                    }
                }
                .padding(.horizontal, 12)
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            angleSlider("Pitch", value: $pitch, range: -90...90, hint: "Elevation of the remote's top")
            angleSlider("Roll", value: $roll, range: -180...180, hint: "Rotation around the remote's top axis")
            Button("Shake", systemImage: "waveform.path") {
                let rest = XRCMotionScenario.steady(reading(pitch: pitch, roll: roll))
                virtual.startMotion(.shake(for: .milliseconds(1200), seed: .random(in: 1...UInt64.max)).then(rest))
            }
            LabeledContent("Quarter Turn") {
                HStack {
                    Button("Counterclockwise", systemImage: "arrow.counterclockwise") { quarterTurn(clockwise: false) }
                    Button("Clockwise", systemImage: "arrow.clockwise") { quarterTurn(clockwise: true) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
            }
            .disabled(pitch != 0 || roll != 0)
        } header: {
            Text("Orientation")
        } footer: {
            Text("Readings in the remote's axes, about 20 per second, with a little noise, sent only while the app asks for them. None while firmware 2.1.2 vibrates. Quarter turns are made face up, seen from above.")
        }
    }

    private func angleSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) {
                Text(value.wrappedValue, format: .number.precision(.fractionLength(0))).monospacedDigit() + Text("°")
            }
            Slider(value: value, in: range, step: 1)
                .accessibilityLabel(title)
                .accessibilityHint(hint)
                .onChange(of: value.wrappedValue) { _, _ in rest() }
        }
    }

    private static let presets: [(title: String, pitch: Double, roll: Double)] = [
        ("Face Up", 0, 0), ("Face Down", 0, 180), ("Upright", 90, 0), ("Upside Down", -90, 0),
        ("Left Side Up", 0, 90), ("Right Side Up", 0, -90),
    ]

    private func set(pitch: Double, roll: Double) {
        self.pitch = pitch
        self.roll = roll
        rest()
    }

    /// A quarter turn flat, face up, in half a second, then rest. The gyroscope reads counterclockwise as positive.
    private func quarterTurn(clockwise: Bool) {
        let turn = XRCMotionScenario.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1),
                                              degreesPerSecond: clockwise ? -180 : 180, for: .milliseconds(500))
        let rest = XRCMotionScenario.steady(reading(pitch: 0, roll: 0))
        virtual.startMotion(turn.then(rest).noise(acceleration: 0.004, rotationRate: 0.3))
    }

    private func rest() {
        virtual.startMotion(XRCMotionScenario.steady(reading(pitch: pitch, roll: roll)).noise(acceleration: 0.004, rotationRate: 0.3))
    }

    /// At rest: 1 g away from the ground. Pitch raises the top; roll 0 is face up, +90 left side up.
    private func reading(pitch: Double, roll: Double) -> XRCMotionScenario.Reading {
        let p = pitch * .pi / 180, r = roll * .pi / 180
        return .init(acceleration: XRCMotionVector(x: -sin(r) * cos(p), y: sin(p), z: cos(r) * cos(p)))
    }

    // MARK: Vibration

    private var vibrationSection: some View {
        Section {
            if virtual.playbacks.isEmpty {
                Text("No vibration received yet.").foregroundStyle(.secondary)
            }
            ForEach(virtual.playbacks.suffix(6).reversed()) { playback in
                PlaybackRow(playback: playback)
            }
        } header: {
            Text("Vibration")
        } footer: {
            Text("What the remote was asked to play, and for how long. Lengths are known for vibrations and documented effects, estimated for other effects. The simulator doesn't reproduce the feel of the motor.")
        }
    }

    // MARK: Screen

    private var screenSection: some View {
        Section {
            ValueRow(title: "Showing", value: virtual.screen.content.kindTitle)
            if virtual.screen.receivedImageByteCount > 0 {
                LabeledContent("Image received") {
                    Text("\(virtual.screen.receivedImageByteCount) of \(XRCScreenImage.byteCount) bytes")
                        .monospacedDigit()
                }
            }
        } header: {
            Text("Screen")
        } footer: {
            Text("The screen above shows images exactly: the bytes XRCKit sent. Texts are approximate (≈): the remote draws them with its own font.")
        }
    }

    // MARK: Link

    private var linkSection: some View {
        Section {
            Picker("Bluetooth", selection: Binding(get: { simulator.availability }, set: { simulator.availability = $0 })) {
                Text("On").tag(XRCAvailability.poweredOn)
                Text("Off").tag(XRCAvailability.poweredOff)
                Text("Not Allowed").tag(XRCAvailability.unauthorized)
            }
            Toggle("In Range", isOn: Binding(get: { virtual.isInRange }, set: { virtual.isInRange = $0 }))
            Toggle("Turned On", isOn: Binding(get: { virtual.isPoweredOn }, set: { $0 ? virtual.powerOn() : virtual.powerOff() }))
            Button("Restart Remote", systemImage: "arrow.clockwise") { virtual.restart() }
                .disabled(!virtual.isPoweredOn)
            ValueRow(title: "App connections", value: "\(virtual.connectionCount)")
            ValueRow(title: "Firmware", value: virtual.firmware.description)
        } header: {
            Text("Link")
        } footer: {
            Text("A simulation proves nothing about a real remote: test on hardware before release.")
        }
    }
}

/// The remote, drawn: its screen and its button. The button can be held; the remote shakes while it
/// vibrates (a glow instead when Reduce Motion is on).
struct VirtualRemoteIllustration: View {
    let virtual: XRCVirtualRemote
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Only the offset changes at each frame: the drawn remote is a separate view whose inputs don't.
        TimelineView(.animation(minimumInterval: 1 / 60, paused: !virtual.isVibrating || reduceMotion)) { context in
            VirtualRemoteBody(virtual: virtual)
                .offset(x: jitter(at: context.date))
        }
        .padding(.vertical, 6)
    }

    private func jitter(at date: Date) -> CGFloat {
        guard virtual.isVibrating, !reduceMotion else { return 0 }
        let amplitude: CGFloat = switch virtual.currentPlayback?.content {
        case .vibration(let steps)?: CGFloat(steps.map(\.strength).max() ?? 2) * 0.8 + 0.6
        default: 2
        }
        return amplitude * CGFloat(sin(date.timeIntervalSinceReferenceDate * 190))
    }
}

/// The drawn remote: its screen and its button.
private struct VirtualRemoteBody: View {
    let virtual: XRCVirtualRemote
    /// Reset by SwiftUI when the touch ends or is taken by a scroll or the sheet.
    @GestureState private var isPressing = false
    /// The button is down because of a touch on it (not the Hold Button switch).
    @State private var pressedByTouch = false

    var body: some View {
        VStack(spacing: 14) {
            VirtualScreenView(content: virtual.screen.content, pointsPerPixel: 2)
            button
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.24), Color(white: 0.1)], startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 34, style: .continuous)
                .strokeBorder(virtual.isVibrating ? Color.purple : Color.white.opacity(0.12), lineWidth: virtual.isVibrating ? 3 : 1)
        )
        .shadow(color: virtual.isVibrating ? .purple.opacity(0.5) : .black.opacity(0.25), radius: virtual.isVibrating ? 14 : 8, y: 4)
        .opacity(virtual.isPoweredOn ? 1 : 0.55)
        .animation(.easeOut(duration: 0.15), value: virtual.isVibrating)
    }

    private var button: some View {
        let pressed = virtual.isButtonPressed
        return Circle()
            .fill(pressed ? Color(white: 0.32) : Color(white: 0.45))
            .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1))
            .frame(width: 64, height: 64)
            .scaleEffect(pressed ? 0.93 : 1)
            .animation(.spring(duration: 0.15), value: pressed)
            .gesture(DragGesture(minimumDistance: 0).updating($isPressing) { _, pressing, _ in pressing = true })
            .onChange(of: isPressing) { _, pressing in
                if pressing {
                    pressedByTouch = true
                    virtual.pressButton()
                } else {
                    releaseTouch()
                }
            }
            .onDisappear(perform: releaseTouch)
            .accessibilityElement()
            .accessibilityLabel("Remote button")
            .accessibilityValue(pressed ? "Pressed" : "Released")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Presses and releases the button. To hold it, use Hold Button.")
            .accessibilityAction { virtual.click() }
    }

    private func releaseTouch() {
        guard pressedByTouch else { return }
        pressedByTouch = false
        virtual.releaseButton()
    }
}

/// The 128 × 64 screen of a virtual remote. Images and a blank screen are drawn pixel for pixel; a text is
/// an approximation, marked as such.
struct VirtualScreenView: View {
    let content: XRCVirtualScreen.Content
    let pointsPerPixel: CGFloat

    var body: some View {
        let width = 128 * pointsPerPixel, height = 64 * pointsPerPixel
        ZStack(alignment: .topLeading) {
            Color.black
            switch content {
            case .blank:
                EmptyView()
            case .image(let image):
                Image(decorative: image.makeCGImage(lit: 1, unlit: 0), scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: width, height: height)
                    .colorMultiply(Color(red: 0.86, green: 0.93, blue: 1))
            case .text:
                Text(content.readableText ?? "")
                    .font(.system(size: 9 * pointsPerPixel, weight: .bold, design: .serif))
                    .foregroundStyle(Color(red: 0.86, green: 0.93, blue: 1))
                    .lineLimit(3)
                    .padding(.horizontal, 4 * pointsPerPixel)
                    .padding(.vertical, 3 * pointsPerPixel)
                    .frame(width: width, height: height, alignment: .topLeading)
                Text("≈")
                    .font(.system(size: 6 * pointsPerPixel, weight: .semibold))
                    .foregroundStyle(.gray)
                    .frame(width: width - 3 * pointsPerPixel, height: height - 2 * pointsPerPixel, alignment: .bottomTrailing)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 2 * pointsPerPixel))
        .padding(3 * pointsPerPixel)
        .background(Color(white: 0.06), in: RoundedRectangle(cornerRadius: 4 * pointsPerPixel))
        .accessibilityElement()
        .accessibilityLabel("Virtual remote screen")
        .accessibilityValue(content.accessibilityDescription)
    }
}

/// One playback the virtual remote received: its shape over time, its length and how it ended.
private struct PlaybackRow: View {
    let playback: XRCVirtualHapticPlayback

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(playback.content.title).font(.subheadline.weight(.semibold))
                Spacer()
                Text(playback.statusTitle)
                    .font(.caption)
                    .foregroundStyle(playback.end == nil ? Color.purple : .secondary)
            }
            PlaybackShape(content: playback.content)
                .frame(height: 18)
                .accessibilityHidden(true)
            Text(playback.length.title).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Vibration steps as bars as long as they last and as tall as they are strong; effects as blocks, waits as
/// gaps.
private struct PlaybackShape: View {
    let content: XRCVirtualHapticPlayback.Content

    var body: some View {
        GeometryReader { geometry in
            let parts = self.parts
            let total = max(parts.reduce(0) { $0 + $1.width }, 1)
            HStack(alignment: .bottom, spacing: 1) {
                ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index]
                    RoundedRectangle(cornerRadius: 2)
                        .fill(part.height == 0 ? Color.clear : Color.purple.opacity(0.35 + 0.2 * part.height))
                        .frame(width: max(2, geometry.size.width * part.width / total - 1),
                               height: geometry.size.height * max(part.height, 0.15) / 3)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    private var parts: [(width: Double, height: Double)] {
        switch content {
        case .vibration(let steps):
            steps.map { (milliseconds($0.duration), Double($0.strength)) }
        case .effects(let slots):
            slots.map { slot in
                switch slot {
                case .effect: (60, 3)
                case .wait(let duration): (milliseconds(duration), 0)
                }
            }
        }
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

private func format(_ duration: Duration) -> String {
    "\(Int(milliseconds(duration).rounded())) ms"
}

private extension XRCVirtualHapticPlayback.Content {
    var title: String {
        switch self {
        case .vibration(let steps): steps.count == 1 ? "Vibration" : "Vibration, \(steps.count) steps"
        case .effects(let slots):
            "Effects " + slots.map { slot in
                switch slot {
                case .effect(let number): "#\(number)"
                case .wait(let duration): "wait \(format(duration))"
                }
            }.joined(separator: ", ")
        }
    }
}

private extension XRCVirtualHapticPlayback.Length {
    var title: String {
        switch self {
        case .known(let duration): "Lasts \(format(duration))"
        case .estimated(let duration): "About \(format(duration)), estimated"
        case .endless: "Never ends: the remote stops responding"
        }
    }
}

private extension XRCVirtualHapticPlayback {
    var statusTitle: String {
        switch end {
        case nil: "Playing"
        case .finished?: "Finished"
        case .interrupted?: "Interrupted"
        }
    }
}

extension XRCVirtualScreen.Content {
    var kindTitle: String {
        switch self {
        case .blank: "Nothing"
        case .text: "Text (approximate rendering)"
        case .image: "Image (exact pixels)"
        }
    }

    var accessibilityDescription: String {
        switch self {
        case .blank: "Blank"
        case .text: "Text: \(readableText ?? "")"
        case .image(let image): image.isBlank ? "Blank image" : "Image, \(image.litPixelCount) pixels lit"
        }
    }
}

/// A label and its value, as in XRCKitUI's screens. Inside a List, LabeledContent stacks them at large text
/// sizes.
private struct ValueRow: View {
    let title: String
    let value: String
    var valueStyle: HierarchicalShapeStyle = .secondary

    var body: some View {
        LabeledContent {
            Text(value).foregroundStyle(valueStyle)
        } label: {
            Text(title).foregroundStyle(.primary)
        }
    }
}
