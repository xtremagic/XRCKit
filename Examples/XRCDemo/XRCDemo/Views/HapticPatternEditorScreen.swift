import SwiftUI
import XRCKit

/// Builds a pattern step by step: add, delete, reorder; XRCKit checks it and explains a refusal.
struct HapticPatternEditorScreen: View {
    @Bindable var model: DemoModel

    private var editor: HapticEditor { model.hapticEditor }
    private var haptics: XRCHaptics { model.remote.haptics }

    var body: some View {
        @Bindable var editor = editor
        List {
            Section {
                Picker("Kind", selection: $editor.mode) {
                    ForEach(HapticEditor.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(editor.mode == .vibration
                     ? "Vibration steps: any remote with vibration. A pause needs a remote with silent pauses."
                     : "Effects of the remote's haptic chip, and silent waits. Specific to the current hardware.")
            }

            Section {
                HapticTimelineView(segments: timeline, height: 44)
                    .padding(.vertical, 4)
                LabeledContent("Length") {
                    Text(lengthText).monospacedDigit().foregroundStyle(.secondary)
                }
                LabeledContent(editor.mode == .vibration ? "Slots" : "Steps") {
                    Text("\(editor.usage.used) of \(editor.usage.limit)")
                        .monospacedDigit()
                        .foregroundStyle(editor.usage.used > editor.usage.limit ? Color.red : Color.secondary)
                }
            } header: {
                Text("Timeline")
            } footer: {
                Text(timelineFooter)
            }

            Section {
                if editor.mode == .vibration {
                    ForEach($editor.vibrationRows) { $row in
                        VibrationStepRow(row: $row)
                    }
                    .onDelete { editor.remove(at: $0) }
                    .onMove { editor.move(from: $0, to: $1) }
                } else {
                    ForEach($editor.effectRows) { $row in
                        EffectStepRow(row: $row)
                    }
                    .onDelete { editor.remove(at: $0) }
                    .onMove { editor.move(from: $0, to: $1) }
                }
                addButtons
            } header: {
                Text("Steps")
            }

            Section {
                if let problem = problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
                Button {
                    Task { await model.playEditedPattern() }
                } label: {
                    Label("Play Pattern", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .primaryAction()
                .disabled(editor.pattern == nil || model.remote.connectionState != .connected)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                if model.remote.connectionState != .connected {
                    Text("Connect the remote to play the pattern.")
                } else if let error = model.hapticError {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Pattern Editor")
        .toolbar {
            EditButton()
        }
    }

    private var addButtons: some View {
        HStack {
            if editor.mode == .vibration {
                Button("Vibration", systemImage: "plus") { editor.addVibration() }
                Spacer()
                Button("Pause", systemImage: "plus") { editor.addPause() }
            } else {
                Button("Effect", systemImage: "plus") { editor.addEffect() }
                Spacer()
                Button("Wait", systemImage: "plus") { editor.addWait() }
            }
        }
        .buttonStyle(.borderless)
        .disabled(!editor.canAddStep)
    }

    private var timeline: [HapticTimelineSegment] {
        guard editor.mode == .vibration else { return editor.timeline }
        return HapticTimelineSegment.segments(editor.vibrationRows.map(\.step), finalPulse: haptics.capabilities.finalPulse)
    }

    private var lengthText: String {
        guard let pattern = editor.pattern else { return "—" }
        if let expected = haptics.expectedDuration(of: pattern) { return expected.title }
        return pattern.duration.title
    }

    private var timelineFooter: String {
        var text = "Nominal lengths, not measured."
        if haptics.capabilities.finalPulse != nil, editor.mode == .vibration {
            text += " The dashed end is the weak pulse this firmware adds."
        }
        if editor.mode == .effects {
            text += " Most effects have no documented length: they are drawn dashed, and the total is a minimum."
        }
        return text
    }

    /// XRCKit's refusal, or why the connected remote can't play it.
    private var problem: String? {
        if let problem = editor.problem { return problem }
        guard let pattern = editor.pattern, model.remote.device != nil, !haptics.supports(pattern) else { return nil }
        if editor.hasPauses, !haptics.capabilities.silentPauses {
            return "This remote can't play silent pauses: its firmware has no silent level. Remove the pauses, or use library effects with waits."
        }
        return "This remote can't play this pattern."
    }
}

private struct VibrationStepRow: View {
    @Binding var row: HapticEditor.VibrationRow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Step", selection: $row.isPause) {
                Text("Vibration").tag(false)
                Text("Pause").tag(true)
            }
            .pickerStyle(.segmented)
            if !row.isPause {
                Picker("Strength", selection: $row.strength) {
                    ForEach(XRCVibration.Strength.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Stepper(value: $row.duration, in: (row.isPause ? 40 : 20)...64_000, step: 20) {
                LabeledContent("Duration") { Text("\(row.duration) ms").monospacedDigit() }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct EffectStepRow: View {
    @Binding var row: HapticEditor.EffectRow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Step", selection: $row.isWait) {
                Text("Effect").tag(false)
                Text("Wait").tag(true)
            }
            .pickerStyle(.segmented)
            if row.isWait {
                Stepper(value: $row.duration, in: 10...1270, step: 10) {
                    LabeledContent("Wait") { Text("\(row.duration) ms").monospacedDigit() }
                }
            } else {
                Picker("Effect", selection: $row.effect) {
                    ForEach(XRCHapticEffect.Category.allCases, id: \.self) { category in
                        Section(category.title) {
                            ForEach(XRCHapticEffect.all.filter { $0.category == category }) { effect in
                                Text(effect.description).tag(effect)
                            }
                        }
                    }
                }
                .pickerStyle(.navigationLink)
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    NavigationStack {
        HapticPatternEditorScreen(model: DemoModel())
    }
}
