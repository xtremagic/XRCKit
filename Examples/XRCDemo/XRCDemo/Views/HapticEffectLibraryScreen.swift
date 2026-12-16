import SwiftUI
import XRCKit

/// Every library effect XRCKit offers, by family: tap one to play it, or add it to the pattern editor.
struct HapticEffectLibraryScreen: View {
    let model: DemoModel
    @State private var searchText = ""

    private var haptics: XRCHaptics { model.remote.haptics }

    var body: some View {
        List {
            Section {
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
                            EffectRow(effect: effect,
                                      canAdd: model.hapticEditor.mode != .effects || model.hapticEditor.canAddStep) {
                                Task { await model.play(effect) }
                            } onAdd: {
                                model.hapticEditor.mode = .effects
                                model.hapticEditor.addEffect(effect)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Effect Library")
        .searchable(text: $searchText, prompt: "Name or number")
    }

    private var footer: String {
        var text = "The effects of the remote's haptic chip (TI DRV2605L, LRA library), specific to the current hardware. Effect 118 plays until stopped, which no firmware can do: XRCKit never offers it."
        if model.remote.connectionState != .connected {
            text = "Connect the remote to play effects. " + text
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
    let onPlay: () -> Void
    let onAdd: () -> Void

    var body: some View {
        HStack {
            Button(action: onPlay) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(effect.number)")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 32, alignment: .leading)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(effect.name)
                        Text(effect.documentedDuration.map { "\($0.milliseconds) ms" } ?? "Length not documented")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Effect \(effect.number), \(effect.name)")
            .accessibilityHint("Plays the effect")

            Button("Add to Pattern Editor", systemImage: "plus.circle", action: onAdd)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(!canAdd)
        }
    }
}

#Preview {
    NavigationStack {
        HapticEffectLibraryScreen(model: DemoModel())
    }
}
