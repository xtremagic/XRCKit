#if os(iOS)
import SwiftUI
import XRCKit

/// The Haptics tab, in the order a newcomer discovers it: a simple vibration, the effects, a pattern of
/// one's own, ready-made patterns, then the remote's technical details.
struct HapticsScreen: View {
    @Bindable var model: XRCDashboardModel
    /// Shows the Pattern Editor after a ready-made pattern was opened in it.
    @State private var isEditorShown = false
    /// The ready-made pattern waiting for the user to confirm that it replaces their edits.
    @State private var patternToOpen: XRCHapticPattern?
    @State private var isConfirmingReplace = false

    private var remote: XRCRemote { model.remote }
    private var haptics: XRCHaptics { remote.haptics }

    var body: some View {
        NavigationStack {
            List {
                playbackSection
                RepeatSection(loop: model.hapticLoop, haptics: haptics)
                vibrationSection
                buildSection
                patternsSection
                capabilitiesSection
            }
            .navigationTitle("Haptics")
            .logButton(model: model)
            .hapticLoopBar(model: model)
            .navigationDestination(isPresented: $isEditorShown) {
                HapticPatternEditorScreen(model: model)
            }
            .confirmationDialog("Replace the steps in the Pattern Editor?", isPresented: $isConfirmingReplace,
                                titleVisibility: .visible, presenting: patternToOpen) { pattern in
                Button("Replace Steps", role: .destructive) { open(pattern) }
            } message: { pattern in
                Text(replaceMessage(pattern))
            }
        }
    }

    // MARK: Opening a Copy

    /// Opens a copy of a ready-made pattern in the Pattern Editor, after a confirmation if it replaces edits.
    private func requestOpen(_ pattern: XRCHapticPattern) {
        guard let content = HapticEditor.Content(pattern) else { return }
        if model.hapticEditor.replacesEdits(with: content) {
            patternToOpen = pattern
            isConfirmingReplace = true
        } else {
            open(pattern)
        }
    }

    private func open(_ pattern: XRCHapticPattern) {
        model.hapticEditor.load(pattern)
        patternToOpen = nil
        isEditorShown = true
    }

    private func replaceMessage(_ pattern: XRCHapticPattern) -> String {
        let kind = HapticEditor.Content(pattern)?.mode == .effects ? "effect" : "vibration"
        return "Your \(kind) steps will be replaced by a copy of \(pattern.name ?? "this pattern")."
    }

    private var unavailableReason: String? {
        if let operation = model.exclusiveOperation { return operation }
        guard remote.connectionState == .connected else { return "Connect the remote in the Remote tab to feel the vibrations." }
        guard haptics.capabilities.vibrations || haptics.capabilities.effects else {
            return "This remote has no haptics."
        }
        return nil
    }

    // MARK: Playback

    private var playbackSection: some View {
        Section {
            if let current = haptics.current {
                LabeledContent {
                    Text(current.expectedDuration.title).monospacedDigit().foregroundStyle(.secondary)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Playing \(name(current))")
                            if current.version == .vibrationSteps, let pulse = haptics.capabilities.finalPulse {
                                Text("Expected length, with a \(pulse.milliseconds) ms end pulse")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "waveform")
                            // Hidden, the playback goes on without its animation.
                            .symbolEffect(.variableColor.iterative, isActive: model.activity.isActive(.haptics))
                    }
                    .foregroundStyle(.pink)
                }
            } else if let last = haptics.lastPlayback, let end = last.end {
                LabeledContent {
                    Text(lastDurationText(last)).foregroundStyle(.secondary).monospacedDigit()
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(last))
                            Text(end.title).font(.caption).foregroundStyle(.secondary)
                            if end == .reported {
                                Text("Timed on this device. Expected \(last.expectedDuration.title).")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: end.symbol)
                    }
                    .foregroundStyle(end == .notReported ? Color.orange : Color.primary)
                }
            } else {
                Label("Nothing played yet", systemImage: "waveform.slash")
                    .foregroundStyle(.secondary)
            }
            if let error = model.hapticError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Now Playing")
        } footer: {
            Text(playbackFooter)
        }
    }

    /// A playback's name: the pattern's, "Vibration" for a single unnamed vibration, "Identify" without one.
    private func name(_ playback: XRCHapticPlayback) -> String {
        guard let pattern = playback.pattern else { return "Identify" }
        if let name = pattern.name { return name }
        return pattern.steps?.count == 1 && pattern.effectSteps == nil ? "Vibration" : "Pattern"
    }

    private func lastDurationText(_ playback: XRCHapticPlayback) -> String {
        guard let endedAt = playback.endedAt else { return "" }
        return "\((endedAt - playback.startedAt).milliseconds) ms"
    }

    private var playbackFooter: String {
        if let end = haptics.lastPlayback?.end, haptics.current == nil {
            guard end == .reported else { return end.explanation }
            return end.explanation + " Bluetooth delays make this timing differ slightly from the expected length."
        }
        return "Plays one pattern at a time. It can't be stopped once started."
    }

    // MARK: Repeat

    /// Loop and Interval. The status and Stop are in the loop bar, on every screen of the tab.
    private struct RepeatSection: View {
        @Bindable var loop: HapticLoop
        let haptics: XRCHaptics

        var body: some View {
            Section {
                Toggle(isOn: $loop.isEnabled) {
                    Label("Loop", systemImage: "repeat")
                }
                if loop.isEnabled {
                    Picker(selection: $loop.interval) {
                        ForEach(HapticLoop.intervals, id: \.self) { Text($0.loopTitle).tag($0) }
                    } label: {
                        Label("Interval", systemImage: "timer")
                    }
                    .accessibilityHint("The rest between the end of one play and the next")
                }
                if !loop.isRunning, let stop = loop.lastStop {
                    Text(stopText(stop))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Repeat")
            } footer: {
                if loop.isEnabled {
                    Text("Your next play repeats \(loop.interval.loopTitle) after each end, until you stop it.")
                }
            }
            .animation(.default, value: loop.isEnabled)
        }

        private func stopText(_ stop: HapticLoop.Stop) -> String {
            let plays = stop.plays == 1 ? "1 play" : "\(stop.plays) plays"
            let reason = stop.reason.hasSuffix(".") ? String(stop.reason.dropLast()) : stop.reason
            var text = "Last loop: \(stop.subject), \(plays). Stopped: \(reason)."
            if loop.isFinishingLastPlay(haptics.current) {
                text += " The vibration in progress finishes on the remote."
            }
            return text
        }
    }

    // MARK: Vibration

    private var vibrationSection: some View {
        Section {
            Picker("Strength", selection: $model.vibrationStrength) {
                ForEach(XRCVibration.Strength.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading) {
                ValueRow(title: "Duration", value: "\(Int(model.vibrationDuration)) ms")
                Slider(value: $model.vibrationDuration, in: 20...2000, step: 20) {
                    Text("Duration")
                } minimumValueLabel: {
                    Text("20 ms").font(.caption)
                } maximumValueLabel: {
                    Text("2 s").font(.caption)
                }
                .accessibilityValue("\(Int(model.vibrationDuration)) milliseconds")
            }

            if let pulse = haptics.capabilities.finalPulse, let vibration = model.vibration {
                PlaybackLengthRows(steps: vibration.duration, pulse: pulse,
                                   total: haptics.expectedDuration(of: XRCHapticPattern(vibration)))
            }

            Button {
                Task { await model.vibrate() }
            } label: {
                Label("Vibrate", systemImage: "waveform")
                    .frame(maxWidth: .infinity)
            }
            .primaryAction()
            .disabled(unavailableReason != nil || !haptics.capabilities.vibrations)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } header: {
            Text("Try a Vibration")
        } footer: {
            if let reason = unavailableReason {
                Text(reason)
            } else if !haptics.capabilities.vibrations {
                Text("This remote doesn't support vibration.")
            } else if let pulse = haptics.capabilities.finalPulse {
                Text("This firmware ends each vibration with a weak \(pulse.milliseconds) ms pulse.")
            } else {
                Text("Durations go by steps of 20 ms.")
            }
        }
    }

    // MARK: Build

    private var buildSection: some View {
        Section {
            NavigationLink {
                HapticEffectLibraryScreen(model: model)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Effect Library")
                        Text("Feel the \(XRCHapticEffect.all.count) built-in effects of the haptic chip")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "books.vertical")
                }
            }
            NavigationLink {
                HapticPatternEditorScreen(model: model)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pattern Editor")
                        Text(editorSummary).font(.caption).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "slider.horizontal.below.rectangle")
                }
            }
        } header: {
            Text("Explore and Build")
        }
    }

    private var editorSummary: String {
        let editor = model.hapticEditor
        guard !editor.isEmpty else { return "Build your own pattern, step by step" }
        let steps = editor.rowCount == 1 ? "1 step" : "\(editor.rowCount) steps"
        return "\(editor.mode.title): \(steps)" + (editor.stepsDuration.map { ", \($0.title)" } ?? "")
    }

    // MARK: Patterns

    private var patternsSection: some View {
        Section {
            ForEach(XRCHapticPattern.predefined, id: \.self) { pattern in
                PatternRow(pattern: pattern, haptics: haptics, isLocked: model.exclusiveOperation != nil) {
                    Task { await model.play(pattern) }
                } onOpen: {
                    requestOpen(pattern)
                }
            }
        } header: {
            Text("Ready-Made Patterns")
        } footer: {
            Text(model.exclusiveOperation
                 ?? "Tap a pattern to play it. Swipe left or touch and hold to open a copy in the editor.")
        }
    }

    // MARK: Capabilities

    private var capabilitiesSection: some View {
        Section {
            DisclosureGroup {
                if remote.device == nil {
                    Text("Shown once the remote is connected.").foregroundStyle(.secondary)
                } else {
                    let capabilities = haptics.capabilities
                    CapabilityRow(title: "Vibration", isAvailable: capabilities.vibrations,
                                  detail: "Plays vibrations of a chosen strength and length.")
                    CapabilityRow(title: "Library effects", isAvailable: capabilities.effects,
                                  detail: "Built-in clicks, bumps and buzzes, with silent pauses between them.")
                    CapabilityRow(title: "Pauses between vibrations", isAvailable: capabilities.silentPauses,
                                  detail: capabilities.silentPauses
                                    ? "Vibration patterns can include silent pauses."
                                    : "This remote can't pause between vibrations. Use effects for pauses.")
                    CapabilityRow(title: "End reports", isAvailable: capabilities.reportsPlaybackEnd,
                                  detail: capabilities.reportsPlaybackEnd
                                    ? "The remote tells the app when each playback ends."
                                    : "XRCKit estimates when each playback ends, from its expected length.")
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("End pulse")
                                Spacer()
                                Text(capabilities.finalPulse.map { "\($0.milliseconds) ms" } ?? "None")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                            Text(capabilities.finalPulse == nil
                                 ? "Vibration sequences end silently."
                                 : "A weak pulse the firmware adds after every vibration sequence. Counted in the playback's length.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "timer").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            } label: {
                Label("Remote Capabilities", systemImage: "cpu")
            }
        } header: {
            Text("Technical Details")
        }
    }
}

/// The vibration's length, the end pulse the firmware adds, and the playback's total, as XRCKit computes
/// it.
struct PlaybackLengthRows: View {
    var stepsTitle = "Vibration"
    let steps: Duration
    let pulse: Duration
    let total: XRCHapticDuration?

    var body: some View {
        VStack(spacing: 4) {
            row(stepsTitle, "\(steps.milliseconds) ms")
            row("End pulse", "+ \(pulse.milliseconds) ms")
            Divider()
            row("Expected total", total?.title ?? "\((steps + pulse).milliseconds) ms", isTotal: true)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func row(_ title: String, _ value: String, isTotal: Bool = false) -> some View {
        HStack {
            Text(title).foregroundStyle(isTotal ? Color.primary : Color.secondary)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(isTotal ? Color.primary : Color.secondary)
        }
        .fontWeight(isTotal ? .semibold : .regular)
    }
}

extension View {
    /// Shows the running loop, with Stop, at the bottom of a Haptics screen.
    func hapticLoopBar(model: XRCDashboardModel) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            HapticLoopBar(loop: model.hapticLoop, haptics: model.remote.haptics,
                          isAnimated: model.activity.isActive(.haptics))
        }
    }
}

/// The running loop: what repeats, its play number and phase, and Stop, always within reach. After Stop,
/// while the loop's last vibration still plays, it says that the vibration finishes on the remote.
private struct HapticLoopBar: View {
    let loop: HapticLoop
    let haptics: XRCHaptics
    let isAnimated: Bool

    private var isFinishing: Bool { loop.isFinishingLastPlay(haptics.current) }

    var body: some View {
        Group {
            if loop.isRunning || isFinishing {
                HStack(spacing: 12) {
                    Image(systemName: "repeat")
                        .font(.title3)
                        .foregroundStyle(loop.isRunning ? Color.pink : Color.secondary)
                        .symbolEffect(.pulse, isActive: isAnimated && loop.phase == .playing)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loop.isRunning ? "Repeating \(loop.subject ?? "")" : "Loop stopped")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                        Text(status)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 8)
                    if loop.isRunning {
                        Button(role: .destructive) {
                            loop.stop(reason: "You tapped Stop")
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .accessibilityLabel("Stop Loop")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.default, value: loop.isRunning || isFinishing)
    }

    private var status: String {
        guard loop.isRunning else { return "The vibration in progress finishes on the remote" }
        switch loop.phase {
        case .idle:
            return ""
        case .waitingForCurrentEnd:
            return "Starts when the current playback ends"
        case .playing:
            return "Play \(loop.currentPlay) · playing"
        case .resting:
            return "Play \(loop.count) done · next in \(loop.interval.loopTitle)"
        }
    }
}

/// A predefined pattern: name, length, timeline, and whether the remote can play it.
private struct PatternRow: View {
    let pattern: XRCHapticPattern
    let haptics: XRCHaptics
    /// Playing is refused (an exclusive operation): opening a copy in the Pattern Editor stays available.
    let isLocked: Bool
    let onPlay: () -> Void
    let onOpen: () -> Void

    /// One time scale for every predefined pattern, so that their lengths compare.
    static let timelineScale = 1600

    private var isConnected: Bool { haptics.capabilities != .none }
    private var isSupported: Bool { !isConnected || haptics.supports(pattern) }
    private var version: XRCHapticPlayback.Version? { haptics.version(of: pattern) }

    var body: some View {
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(pattern.name ?? "Pattern")
                        .font(.body.weight(.medium))
                        .foregroundStyle(isSupported ? Color.primary : Color.secondary)
                    Spacer(minLength: 8)
                    Text(lengthText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Color.secondary)
                }
                HapticTimelineView(segments: HapticTimelineSegment.segments(
                    of: pattern, version: version, finalPulse: haptics.capabilities.finalPulse), height: 22,
                    scale: Self.timelineScale)
                    .opacity(isSupported ? 1 : 0.4)
                if !isSupported {
                    Text("This remote can't play it: it needs library effects or silent pauses.")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                } else if let version {
                    Text("Plays as \(version.title)")
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .disabled(isLocked)
        .swipeActions(edge: .trailing) {
            Button("Open in Editor", systemImage: "square.and.pencil", action: onOpen)
                .tint(.indigo)
        }
        .contextMenu {
            Button("Open in Editor", systemImage: "square.and.pencil", action: onOpen)
        }
        .accessibilityHint(isSupported ? "Plays the pattern" : "Not supported by this remote")
        .accessibilityAction(named: "Open in Editor", onOpen)
    }

    private var lengthText: String {
        if isConnected, let expected = haptics.expectedDuration(of: pattern) { return expected.title }
        return pattern.duration.title
    }
}

private struct CapabilityRow: View {
    let title: String
    let isAvailable: Bool
    let detail: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: isAvailable ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(isAvailable ? Color.green : Color.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isAvailable ? "Available" : "Not available")
    }
}

#Preview {
    HapticsScreen(model: XRCDashboardModel())
}
#endif
