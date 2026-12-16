import SwiftUI
import XRCKit

/// Vibrations, predefined patterns, library effects and custom patterns, with the playback state and what
/// the connected remote's haptics can do.
struct HapticsScreen: View {
    @Bindable var model: DemoModel

    private var remote: XRCRemote { model.remote }
    private var haptics: XRCHaptics { remote.haptics }

    var body: some View {
        NavigationStack {
            List {
                playbackSection
                vibrationSection
                patternsSection
                moreSection
                capabilitiesSection
            }
            .navigationTitle("Haptics")
            .logButton(model: model)
        }
    }

    private var unavailableReason: String? {
        guard remote.connectionState == .connected else { return "Connect the remote to play haptics." }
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
                    Text(current.expectedDuration.title).foregroundStyle(.secondary)
                } label: {
                    Label("Playing \(current.pattern.map { $0.name ?? "Pattern" } ?? "Identify")", systemImage: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: true)
                        .foregroundStyle(.pink)
                }
            } else {
                Label("Idle", systemImage: "waveform.slash")
                    .foregroundStyle(.secondary)
            }
            if let last = haptics.lastPlayback, let end = last.end {
                LabeledContent {
                    Text(lastDurationText(last)).foregroundStyle(.secondary).monospacedDigit()
                } label: {
                    Label(end.title, systemImage: end.symbol)
                        .foregroundStyle(end == .notReported ? Color.orange : Color.primary)
                }
            }
            if let error = model.hapticError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Playback")
        } footer: {
            Text(playbackFooter)
        }
    }

    private func lastDurationText(_ playback: XRCHapticPlayback) -> String {
        guard let endedAt = playback.endedAt else { return "" }
        return "\((endedAt - playback.startedAt).milliseconds) ms"
    }

    private var playbackFooter: String {
        if let end = haptics.lastPlayback?.end, haptics.current == nil {
            return end.explanation + " Times are measured on the iPhone, not on the motor."
        }
        return "One playback at a time: XRCKit refuses a new one while another plays and queues nothing. A playback can't be stopped once the remote accepted it."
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
            Text("Vibration")
        } footer: {
            if let reason = unavailableReason {
                Text(reason)
            } else if !haptics.capabilities.vibrations {
                Text("This remote doesn't support vibration.")
            } else {
                Text("Durations are multiples of 20 ms. \(finalPulseNote)")
            }
        }
    }

    private var finalPulseNote: String {
        if let pulse = haptics.capabilities.finalPulse {
            "This firmware adds a weak \(pulse.milliseconds) ms pulse after each vibration."
        } else {
            ""
        }
    }

    // MARK: Patterns

    private var patternsSection: some View {
        Section {
            ForEach(XRCHapticPattern.predefined, id: \.self) { pattern in
                PatternRow(pattern: pattern, haptics: haptics) {
                    Task { await model.play(pattern) }
                } onEdit: {
                    model.hapticEditor.load(pattern)
                }
            }
        } header: {
            Text("Predefined Patterns")
        } footer: {
            Text("Tap a pattern to play it. Each one has a library-effect version and a vibration version; the remote plays the first it can. A pattern it can't play is marked, never approximated. Lengths are nominal, not measured; effects of undocumented length are dashed. One time scale for all.")
        }
    }

    // MARK: More

    private var moreSection: some View {
        Section {
            NavigationLink {
                HapticPatternEditorScreen(model: model)
            } label: {
                Label("Pattern Editor", systemImage: "slider.horizontal.below.rectangle")
            }
            NavigationLink {
                HapticEffectLibraryScreen(model: model)
            } label: {
                LabeledContent {
                    Text("\(XRCHapticEffect.all.count)").foregroundStyle(.secondary)
                } label: {
                    Label("Effect Library", systemImage: "books.vertical")
                }
            }
        }
    }

    // MARK: Capabilities

    @ViewBuilder
    private var capabilitiesSection: some View {
        Section {
            if remote.device == nil {
                Text("Reported once connected.").foregroundStyle(.secondary)
            } else {
                let capabilities = haptics.capabilities
                CapabilityRow(title: "Vibration", isAvailable: capabilities.vibrations)
                CapabilityRow(title: "Library effects", isAvailable: capabilities.effects)
                CapabilityRow(title: "Silent pauses", isAvailable: capabilities.silentPauses)
                CapabilityRow(title: "End reports", isAvailable: capabilities.reportsPlaybackEnd)
                ValueRow(title: "Final pulse", value: capabilities.finalPulse.map { "\($0.milliseconds) ms, weak" } ?? "None")
            }
        } header: {
            Text("Capabilities")
        } footer: {
            Text("Without silent pauses, XRCKit refuses vibration steps with a pause: the firmware's lowest level still vibrates. Without end reports, XRCKit estimates when a playback ends.")
        }
    }
}

/// A predefined pattern: name, length, timeline, and whether the remote can play it.
private struct PatternRow: View {
    let pattern: XRCHapticPattern
    let haptics: XRCHaptics
    let onPlay: () -> Void
    let onEdit: () -> Void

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
                    Text(version.title.capitalized)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .contextMenu {
            Button("Copy to Pattern Editor", systemImage: "square.and.pencil", action: onEdit)
        }
        .accessibilityHint(isSupported ? "Plays the pattern" : "Not supported by this remote")
        .accessibilityAction(named: "Copy to Pattern Editor", onEdit)
    }

    private var lengthText: String {
        if isConnected, let expected = haptics.expectedDuration(of: pattern) { return expected.title }
        return pattern.duration.title
    }
}

private struct CapabilityRow: View {
    let title: String
    let isAvailable: Bool

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: isAvailable ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(isAvailable ? Color.green : Color.secondary)
        }
        .accessibilityValue(isAvailable ? "Available" : "Not available")
    }
}

#Preview {
    HapticsScreen(model: DemoModel())
}
