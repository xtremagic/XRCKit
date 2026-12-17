import SwiftUI
import XRCKit

/// Every library effect XRCKit offers, by family. Tapping an effect plays it on the remote (a preview);
/// its Add button appends it to the Pattern Editor's effect sequence.
struct HapticEffectLibraryScreen: View {
    let model: DemoModel
    @State private var searchText = ""
    /// The effect just added, and its step number, for the confirmation.
    @State private var added: (effect: XRCHapticEffect, step: Int)?
    @State private var addCount = 0

    private var haptics: XRCHaptics { model.remote.haptics }
    private var editor: HapticEditor { model.hapticEditor }

    var body: some View {
        List {
            Section {
                patternSummary
                if let error = model.hapticError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                }
            } footer: {
                Text(footer)
            }
            ForEach(XRCHapticEffect.Category.allCases, id: \.self) { category in
                let effects = filtered(category)
                if !effects.isEmpty {
                    Section(category.title) {
                        ForEach(effects) { effect in
                            EffectRow(effect: effect, canAdd: editor.canAddEffect,
                                      wasJustAdded: added?.effect == effect) {
                                Task { await model.play(effect) }
                            } onAdd: {
                                if let step = editor.addFromLibrary(effect) {
                                    added = (effect, step)
                                    addCount += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Effect Library")
        .searchable(text: $searchText, prompt: "Name or number")
        .sensoryFeedback(.success, trigger: addCount)
        .task(id: addCount) {
            guard added != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            added = nil
        }
    }

    /// The pattern the Add buttons fill, with a way to open it.
    private var patternSummary: some View {
        NavigationLink {
            HapticPatternEditorScreen(model: model)
        } label: {
            LabeledContent {
                Text("\(editor.effectRows.count)/\(XRCHapticPattern.maximumEffectSteps)")
                    .monospacedDigit()
                    .accessibilityLabel("\(editor.effectRows.count) of \(XRCHapticPattern.maximumEffectSteps) steps")
                    .contentTransition(.numericText())
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your Effect Pattern")
                        Text(addedText).font(.caption).foregroundStyle(added == nil ? Color.secondary : Color.green)
                    }
                } icon: {
                    Image(systemName: "slider.horizontal.below.rectangle")
                }
            }
        }
        .animation(.default, value: addCount)
    }

    private var addedText: String {
        if let added { return "\(added.effect.name) added as step \(added.step)" }
        if !editor.canAddEffect { return "Full: remove a step in the Pattern Editor to add more" }
        return editor.effectRows.isEmpty ? "Empty: tap Add on an effect" : "Open in the Pattern Editor"
    }

    private var footer: String {
        var text = "Tap an effect to feel it on the remote. Tap Add to put it at the end of your effect pattern. These are the effects of the remote's haptic chip (TI DRV2605L), specific to the current hardware. Effect 118 plays until stopped, which no firmware can do: XRCKit never offers it."
        if model.remote.connectionState != .connected {
            text = "Connect the remote to feel the effects. " + text
        } else if !haptics.capabilities.effects {
            text = "This remote has no library effects. " + text
        }
        return text
    }

    private func filtered(_ category: XRCHapticEffect.Category) -> [XRCHapticEffect] {
        XRCHapticEffect.all.filter { effect in
            effect.category == category
                && (searchText.isEmpty || effect.description.localizedCaseInsensitiveContains(searchText))
        }
    }
}

private struct EffectRow: View {
    let effect: XRCHapticEffect
    let canAdd: Bool
    let wasJustAdded: Bool
    let onPlay: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onPlay) {
                HStack(spacing: 12) {
                    Image(systemName: "play.circle")
                        .font(.title3)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(effect.name)
                        Text("No. \(effect.number) · " + (effect.documentedDuration.map { "\($0.milliseconds) ms" } ?? "length not documented"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Effect \(effect.number), \(effect.name)")
            .accessibilityHint("Plays the effect on the remote")

            Button(action: onAdd) {
                Label(wasJustAdded ? "Added" : "Add", systemImage: wasJustAdded ? "checkmark" : "plus")
                    .font(.subheadline.weight(.medium))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(minWidth: 72)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(wasJustAdded ? .green : .accentColor)
            .disabled(!canAdd && !wasJustAdded)
            .accessibilityLabel("Add \(effect.name) to the pattern")
            .animation(.snappy, value: wasJustAdded)
        }
    }
}

#Preview {
    NavigationStack {
        HapticEffectLibraryScreen(model: DemoModel())
    }
}
