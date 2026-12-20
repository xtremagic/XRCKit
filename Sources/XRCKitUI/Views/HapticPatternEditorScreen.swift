#if os(iOS)
import SwiftUI
import XRCKit

/// Builds a pattern step by step: a numbered timeline, the steps in playing order, explicit actions to add
/// a vibration, an effect or a pause, a sheet to change a step. XRCKit checks the pattern and explains a
/// refusal; nothing is rounded or cut.
struct HapticPatternEditorScreen: View {
    @Bindable var model: XRCDashboardModel
    @State private var editing: EditedStep?
    @State private var isConfirmingClear = false
    /// The example waiting for the user to confirm that it replaces their edits.
    @State private var exampleToLoad: HapticEditor.Example?
    @State private var isConfirmingExample = false

    /// The step shown in the step sheet.
    enum EditedStep: Identifiable, Hashable {
        case vibration(UUID)
        case effect(UUID)

        var id: Self { self }
    }

    private var editor: HapticEditor { model.hapticEditor }
    private var haptics: XRCHaptics { model.remote.haptics }
    private var isConnected: Bool { model.remote.connectionState == .connected }
    /// The connected remote can't stay silent between vibration steps (firmware 2.1.x).
    private var pausesUnsupported: Bool { model.remote.device != nil && !haptics.capabilities.silentPauses }
    /// Pauses between vibration steps are offered only when the remote reports it can play them.
    private var offersVibrationPauses: Bool { haptics.capabilities.silentPauses }

    var body: some View {
        @Bindable var editor = editor
        List {
            Section {
                Picker("Kind", selection: $editor.mode) {
                    ForEach(HapticEditor.Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(modeExplanation)
            }

            if editor.isEmpty {
                emptyState
            } else {
                sequenceSection
                stepsSection
            }
            addSection
            examplesSection
        }
        .navigationTitle("Pattern Editor")
        .hapticLoopBar(model: model)
        .toolbar {
            if !editor.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Clear All Steps", systemImage: "trash", role: .destructive) { isConfirmingClear = true }
                    }
                    EditButton()
                }
            }
        }
        .confirmationDialog("Remove all \(editor.mode == .effects ? "effect" : "vibration") steps?",
                            isPresented: $isConfirmingClear, titleVisibility: .visible) {
            Button("Clear All Steps", role: .destructive) { editor.clear() }
        }
        .confirmationDialog("Replace your steps?", isPresented: $isConfirmingExample, titleVisibility: .visible,
                            presenting: exampleToLoad) { example in
            Button("Replace Steps", role: .destructive) { editor.load(example) }
        } message: { example in
            Text("Your \(example.mode == .effects ? "effect" : "vibration") steps will be replaced by \(example.name).")
        }
        .sheet(item: $editing) { step in
            StepSheet(model: model, step: step, pausesUnsupported: pausesUnsupported,
                      offersVibrationPauses: offersVibrationPauses)
                .presentationDetents([.medium, .large])
        }
        .animation(.default, value: editor.isEmpty)
    }

    private var modeExplanation: String {
        switch editor.mode {
        case .vibration:
            offersVibrationPauses
                ? "Each step runs the motor at its own strength and length. Pauses keep it silent."
                : "Each step runs the motor at its own strength and length. For pauses, use Effects."
        case .effects:
            "Built-in clicks, bumps and buzzes, with silent pauses between them. Up to \(XRCHapticPattern.maximumEffectSteps) steps, pauses included."
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        Section {
            ContentUnavailableView {
                Label("No Steps Yet", systemImage: "waveform.badge.plus")
            } description: {
                Text(editor.mode == .vibration
                     ? "Steps play from top to bottom. Add a vibration, or start from an example below."
                     : "Steps play from top to bottom. Add an effect here or from the Effect Library, or start from an example below.")
            }
        }
    }

    // MARK: Sequence

    private var sequenceSection: some View {
        Section {
            SequenceTimeline(segments: timeline, haptics: haptics, pattern: editor.pattern,
                             isAnimated: model.activity.isActive(.haptics))
                .padding(.vertical, 6)
            lengthRows
            LabeledContent(editor.mode == .vibration ? "Room used" : "Steps") {
                Text("\(editor.usage.used) of \(editor.usage.limit)")
                    .monospacedDigit()
                    .foregroundStyle(editor.usage.used > editor.usage.limit ? Color.red : Color.secondary)
            }
            if let problem {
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
            // During a loop, Play replaces it: the new pattern starts when the current playback ends.
            .disabled(editor.pattern == nil || !isConnected || problem != nil
                      || (haptics.isPlaying && !model.hapticLoop.isRunning) || model.exclusiveOperation != nil)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } header: {
            Text("Pattern")
        } footer: {
            Text(sequenceFooter)
        }
    }

    @ViewBuilder
    private var lengthRows: some View {
        if editor.mode == .vibration, let pulse = haptics.capabilities.finalPulse,
           case .nominal(let steps)? = editor.stepsDuration {
            PlaybackLengthRows(stepsTitle: "Steps", steps: steps, pulse: pulse, total: editor.pattern.flatMap(haptics.expectedDuration(of:)))
        } else {
            LabeledContent("Length") {
                Text(editor.stepsDuration?.title ?? "—").monospacedDigit().foregroundStyle(Color.secondary)
            }
        }
    }

    private var timeline: [HapticTimelineSegment] {
        guard editor.mode == .vibration else { return editor.timeline }
        return HapticTimelineSegment.segments(editor.vibrationRows.map(\.step), finalPulse: haptics.capabilities.finalPulse)
    }

    private var sequenceFooter: String {
        var parts: [String] = []
        if let operation = model.exclusiveOperation {
            parts.append(operation)
        } else if !isConnected {
            parts.append("Connect the remote to play the pattern.")
        }
        if let error = model.hapticError { parts.append(error) }
        if editor.mode == .vibration {
            parts.append("Heights show strengths.")
            if haptics.capabilities.finalPulse != nil { parts.append("The dashed end is the weak pulse the firmware adds.") }
            parts.append("Each started 1.28 s of a step uses one of \(XRCHapticPattern.maximumSlots) slots.")
        } else if editor.effectRows.contains(where: { !$0.isWait && $0.effect.documentedDuration == nil }) {
            parts.append("Dashed effects have no documented length: the total is a minimum.")
        }
        return parts.joined(separator: " ")
    }

    /// XRCKit's refusal, or why the connected remote can't play it.
    private var problem: String? {
        if let problem = editor.problem { return problem }
        guard let pattern = editor.pattern, model.remote.device != nil, !haptics.supports(pattern) else { return nil }
        if editor.hasPauses, pausesUnsupported {
            return "This remote can't pause between vibrations. Remove the pauses, or use Effects."
        }
        return "This remote can't play this pattern."
    }

    // MARK: Steps

    private var stepsSection: some View {
        Section {
            switch editor.mode {
            case .vibration:
                ForEach(Array(editor.vibrationRows.enumerated()), id: \.element.id) { index, row in
                    Button { editing = .vibration(row.id) } label: {
                        StepRow(number: index + 1, row: .vibration(row),
                                warning: row.isPause && pausesUnsupported ? "This remote can't play pauses here" : nil)
                    }
                    .swipeActions(edge: .leading) { duplicateAction(index) }
                }
                .onDelete { editor.remove(at: $0) }
                .onMove { editor.move(from: $0, to: $1) }
            case .effects:
                ForEach(Array(editor.effectRows.enumerated()), id: \.element.id) { index, row in
                    Button { editing = .effect(row.id) } label: {
                        StepRow(number: index + 1, row: .effect(row), warning: nil)
                    }
                    .swipeActions(edge: .leading) { duplicateAction(index) }
                }
                .onDelete { editor.remove(at: $0) }
                .onMove { editor.move(from: $0, to: $1) }
            }
        } header: {
            Text("Steps, in Playing Order")
        } footer: {
            Text("Tap a step to change it. Swipe left to delete it, right to duplicate it. Tap Edit to reorder.")
        }
    }

    private func duplicateAction(_ index: Int) -> some View {
        Button("Duplicate", systemImage: "plus.square.on.square") { editor.duplicate(at: index) }
            .tint(.indigo)
            .disabled(!editor.canAddStep)
    }

    // MARK: Adding

    private var addSection: some View {
        Section {
            switch editor.mode {
            case .vibration:
                Button("Add Vibration", systemImage: "waveform") { editor.addVibration() }
                if offersVibrationPauses {
                    Button("Add Pause", systemImage: "pause.circle") { editor.addPause() }
                }
            case .effects:
                Button("Add Effect…", systemImage: "sparkles") { editing = .effect(editor.addEffect()) }
                Button("Add Pause", systemImage: "pause.circle") { editor.addWait() }
            }
        } header: {
            Text("Add a Step")
        } footer: {
            if !editor.canAddStep {
                Text("The pattern is full.")
            }
        }
        .disabled(!editor.canAddStep)
    }

    // MARK: Examples

    private var examplesSection: some View {
        Section {
            ForEach(HapticEditor.examples) { example in
                Button {
                    if editor.replacesEdits(with: HapticEditor.Content(example)) {
                        exampleToLoad = example
                        isConfirmingExample = true
                    } else {
                        editor.load(example)
                    }
                } label: {
                    LabeledContent {
                        Text(example.mode.title).font(.caption).foregroundStyle(Color.secondary)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(example.name).foregroundStyle(Color.primary)
                            Text(example.summary).font(.caption).foregroundStyle(Color.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("Start From an Example")
        } footer: {
            Text("You can also open a ready-made pattern from the Haptics tab.")
        }
    }
}

/// The pattern's timeline, with the step estimated to be playing while the remote plays this pattern.
private struct SequenceTimeline: View {
    let segments: [HapticTimelineSegment]
    let haptics: XRCHaptics
    let pattern: XRCHapticPattern?
    /// The Haptics tab is in use: hidden, the highlight stops following the playback, which goes on.
    let isAnimated: Bool

    /// The playback of this very pattern, if one is in progress.
    private var playback: XRCHapticPlayback? {
        guard let current = haptics.current, let pattern, current.pattern == pattern else { return nil }
        return current
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05, paused: playback == nil || !isAnimated)) { _ in
            let active = playback.flatMap {
                HapticTimelineSegment.estimatedSegment(at: ContinuousClock.now - $0.startedAt, in: segments)
            }
            VStack(alignment: .leading, spacing: 6) {
                // Past an effect of unknown length the current step can't be estimated: nothing is highlighted.
                HapticTimelineView(segments: segments, height: 48, showsNumbers: true,
                                   activeID: segments.first { $0.id == active }?.duration == nil ? nil : active)
                Text(caption(active))
                    .font(.caption)
                    .foregroundStyle(playback == nil ? Color.secondary : Color.pink)
                    .monospacedDigit()
            }
        }
    }

    private func caption(_ active: Int?) -> String {
        guard playback != nil else { return "Each block is a step: its width is its length." }
        guard let active, let segment = segments.first(where: { $0.id == active }) else { return "Ending…" }
        guard let number = segment.number else { return "End pulse (estimated)" }
        guard segment.duration != nil else {
            return "Playing from step \(number): the current step can't be estimated"
        }
        return "Playing step \(number) of \(segments.compactMap(\.number).count) (estimated)"
    }
}

/// One step of the list: its number, kind, details and length.
private struct StepRow: View {
    enum Row {
        case vibration(HapticEditor.VibrationRow)
        case effect(HapticEditor.EffectRow)
    }

    let number: Int
    let row: Row
    let warning: String?

    var body: some View {
        HStack(spacing: 12) {
            Text("\(number)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.secondary)
                .frame(width: 24, height: 24)
                .background(Color.secondary.opacity(0.15), in: Circle())
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.primary)
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    Text(subtitle).font(.caption).foregroundStyle(Color.secondary)
                }
            }
            Spacer(minLength: 8)
            Text(length)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Color.secondary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number): \(spokenDescription), \(length == "—" ? "length not documented" : length)")
        .accessibilityHint("Opens the step to change it")
    }

    private var isPause: Bool {
        switch row {
        case .vibration(let row): row.isPause
        case .effect(let row): row.isWait
        }
    }

    private var symbol: String { isPause ? "pause.circle" : (isEffect ? "sparkles" : "waveform") }
    private var tint: Color { isPause ? .secondary : (isEffect ? .purple : .pink) }
    private var isEffect: Bool { if case .effect = row { true } else { false } }

    private var title: String {
        switch row {
        case .vibration(let row): row.isPause ? "Pause" : "Vibration"
        case .effect(let row): row.isWait ? "Pause" : row.effect.title.text
        }
    }

    private var subtitle: String {
        switch row {
        case .vibration(let row): row.isPause ? "Silent" : row.strength.title
        case .effect(let row): row.isWait ? "Silent" : "Effect"
        }
    }

    /// For VoiceOver: "Effect 21, Medium Click 1, 100 percent", "Vibration, Strong".
    private var spokenDescription: String {
        if case .effect(let row) = row, !row.isWait { return row.effect.title.spokenText }
        return "\(title), \(subtitle)"
    }

    private var length: String {
        switch row {
        case .vibration(let row): "\(row.duration) ms"
        case .effect(let row):
            row.isWait ? "\(row.duration) ms" : (row.effect.documentedDuration.map { "\($0.milliseconds) ms" } ?? "—")
        }
    }
}

/// Changes one step: its kind, strength, effect and length, with a way to feel it.
private struct StepSheet: View {
    let model: XRCDashboardModel
    let step: HapticPatternEditorScreen.EditedStep
    let pausesUnsupported: Bool
    let offersVibrationPauses: Bool
    @Environment(\.dismiss) private var dismiss

    private var editor: HapticEditor { model.hapticEditor }
    private var canPlay: Bool {
        model.remote.connectionState == .connected && !model.remote.haptics.isPlaying && model.exclusiveOperation == nil
    }

    var body: some View {
        @Bindable var editor = editor
        NavigationStack {
            Form {
                switch step {
                case .vibration(let id):
                    if let index = editor.vibrationRows.firstIndex(where: { $0.id == id }) {
                        vibrationForm($editor.vibrationRows[index])
                    }
                case .effect(let id):
                    if let index = editor.effectRows.firstIndex(where: { $0.id == id }) {
                        effectForm($editor.effectRows[index])
                    }
                }
                Section {
                    Button("Delete Step", systemImage: "trash", role: .destructive) {
                        delete()
                        dismiss()
                    }
                    .tint(.red)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var title: String {
        switch step {
        case .vibration(let id): (editor.vibrationRows.firstIndex { $0.id == id }).map { "Step \($0 + 1)" } ?? "Step"
        case .effect(let id): (editor.effectRows.firstIndex { $0.id == id }).map { "Step \($0 + 1)" } ?? "Step"
        }
    }

    private func delete() {
        switch step {
        case .vibration(let id): editor.vibrationRows.removeAll { $0.id == id }
        case .effect(let id): editor.effectRows.removeAll { $0.id == id }
        }
    }

    @ViewBuilder
    private func vibrationForm(_ row: Binding<HapticEditor.VibrationRow>) -> some View {
        // A pause is offered only on a remote that plays it; a pause already there can still become a vibration.
        if offersVibrationPauses || row.wrappedValue.isPause {
            Section {
                Picker("Step", selection: row.isPause) {
                    Text("Vibration").tag(false)
                    Text("Pause").tag(true)
                }
                .pickerStyle(.segmented)
                if row.wrappedValue.isPause, pausesUnsupported {
                    Label("This remote can't pause between vibrations.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
        }
        if !row.wrappedValue.isPause {
            Section("Strength") {
                Picker("Strength", selection: row.strength) {
                    ForEach(XRCVibration.Strength.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        durationSection(row.duration, range: (row.wrappedValue.isPause ? 40 : 20)...2560, step: 20,
                        footer: offersVibrationPauses || row.wrappedValue.isPause
                            ? "Steps of 20 ms. A pause lasts at least 40 ms." : "Steps of 20 ms.")
        if !row.wrappedValue.isPause {
            Section {
                Button("Feel This Step", systemImage: "play.circle") {
                    Task { await model.preview(row.wrappedValue.step) }
                }
                .disabled(!canPlay)
            } footer: {
                if model.remote.connectionState != .connected { Text("Connect the remote to feel the step.") }
            }
        }
    }

    @ViewBuilder
    private func effectForm(_ row: Binding<HapticEditor.EffectRow>) -> some View {
        Section {
            Picker("Step", selection: row.isWait) {
                Text("Effect").tag(false)
                Text("Pause").tag(true)
            }
            .pickerStyle(.segmented)
        }
        if row.wrappedValue.isWait {
            durationSection(row.duration, range: 10...1270, step: 10, footer: "Steps of 10 ms, up to 1.27 s. The remote stays silent.")
        } else {
            Section {
                Picker("Effect", selection: row.effect) {
                    ForEach(XRCHapticEffect.Category.allCases, id: \.self) { category in
                        Section(category.title) {
                            ForEach(XRCHapticEffect.all.filter { $0.category == category }) { effect in
                                Text(effect.title.text)
                                    .accessibilityLabel(effect.title.spokenText)
                                    .tag(effect)
                            }
                        }
                    }
                }
                .pickerStyle(.navigationLink)
                LabeledContent("Length", value: row.wrappedValue.effect.documentedDuration
                    .map { "\($0.milliseconds) ms" } ?? "Not documented")
                Button("Feel This Effect", systemImage: "play.circle") {
                    Task { await model.play(row.wrappedValue.effect) }
                }
                .disabled(!canPlay)
            } footer: {
                Text("The effect's length is set by the haptic chip; most aren't documented.")
            }
        }
    }

    private func durationSection(_ value: Binding<Int>, range: ClosedRange<Int>, step: Int, footer: String) -> some View {
        Section {
            Stepper(value: value, in: range, step: step) {
                LabeledContent("Duration") { Text("\(value.wrappedValue) ms").monospacedDigit() }
            }
            Slider(value: Binding(get: { Double(value.wrappedValue) },
                                  set: { value.wrappedValue = Int(($0 / Double(step)).rounded()) * step }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: Double(step)) {
                Text("Duration")
            }
            .accessibilityValue("\(value.wrappedValue) milliseconds")
        } footer: {
            Text(footer)
        }
    }
}

#Preview {
    NavigationStack {
        HapticPatternEditorScreen(model: XRCDashboardModel())
    }
}
#endif
