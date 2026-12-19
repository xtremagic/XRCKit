#if os(iOS)
import Foundation
import Observation
import XRCKit

/// The Haptics tab's pattern editor: steps the user adds, removes and reorders, turned into an
/// ``XRCHapticPattern`` by XRCKit, which checks it. Nothing is rounded or cut here: an invalid pattern is
/// shown with XRCKit's reason.
@MainActor
@Observable
final class HapticEditor {
    enum Mode: String, CaseIterable, Identifiable {
        /// Vibration steps: any remote with vibration.
        case vibration
        /// Library effects: remotes with the haptic chip's effects.
        case effects

        var id: Self { self }
        var title: String {
            switch self {
            case .vibration: "Vibrations"
            case .effects: "Effects"
            }
        }
    }

    struct VibrationRow: Identifiable, Hashable {
        let id = UUID()
        var isPause = false
        var strength: XRCVibration.Strength = .medium
        /// Milliseconds.
        var duration = 200

        var step: XRCHapticStep {
            isPause ? .pause(.milliseconds(duration)) : .vibrate(strength, for: .milliseconds(duration))
        }
    }

    struct EffectRow: Identifiable, Hashable {
        let id = UUID()
        var isWait = false
        var effect: XRCHapticEffect = .strongClick
        /// Milliseconds, for a wait.
        var duration = 200

        var step: XRCHapticEffectStep {
            isWait ? .wait(.milliseconds(duration)) : .effect(effect)
        }
    }

    /// A ready-made sequence to start from.
    struct Example: Identifiable {
        let name: String
        let summary: String
        let mode: Mode
        let vibrations: [VibrationRow]
        let effects: [EffectRow]

        var id: String { name }
    }

    var mode: Mode = .vibration
    /// Empty at first: the editor explains how to start.
    var vibrationRows: [VibrationRow] = []
    var effectRows: [EffectRow] = []

    /// The edited pattern, if XRCKit accepts it.
    var pattern: XRCHapticPattern? { try? makePattern() }

    /// Why XRCKit refuses the pattern, in its words; `nil` when it accepts it or there's nothing to check.
    var problem: String? {
        guard !isEmpty else { return nil }
        do throws(XRCError) {
            _ = try makePattern()
            return nil
        } catch .invalidArgument(let detail) {
            return detail.prefix(1).uppercased() + detail.dropFirst() + "."
        } catch {
            return error.description
        }
    }

    func makePattern() throws(XRCError) -> XRCHapticPattern {
        switch mode {
        case .vibration: try XRCHapticPattern(vibrationRows.map(\.step), name: "Custom Pattern")
        case .effects: try XRCHapticPattern(effects: effectRows.map(\.step), name: "Custom Pattern")
        }
    }

    /// True if the vibration steps hold a pause.
    var hasPauses: Bool { mode == .vibration && vibrationRows.contains(where: \.isPause) }

    /// The room the steps take: slots of 1.28 s for vibration steps, steps for library effects.
    var usage: (used: Int, limit: Int) {
        switch mode {
        case .vibration: (vibrationRows.reduce(0) { $0 + $1.step.slotCount }, XRCHapticPattern.maximumSlots)
        case .effects: (effectRows.count, XRCHapticPattern.maximumEffectSteps)
        }
    }

    var canAddStep: Bool { usage.used < usage.limit }
    /// True if one more effect fits, whatever the current mode (the Effect Library adds to effects).
    var canAddEffect: Bool { effectRows.count < XRCHapticPattern.maximumEffectSteps }

    var rowCount: Int { mode == .vibration ? vibrationRows.count : effectRows.count }
    var isEmpty: Bool { rowCount == 0 }

    /// The nominal length of the steps alone, without what the firmware adds; `nil` while empty or invalid.
    var stepsDuration: XRCHapticDuration? { pattern?.duration }

    // MARK: Editing

    @discardableResult
    func addVibration() -> UUID {
        let row = VibrationRow()
        vibrationRows.append(row)
        return row.id
    }

    @discardableResult
    func addPause() -> UUID {
        let row = VibrationRow(isPause: true, duration: 200)
        vibrationRows.append(row)
        return row.id
    }

    @discardableResult
    func addEffect(_ effect: XRCHapticEffect = .strongClick) -> UUID {
        let row = EffectRow(effect: effect)
        effectRows.append(row)
        return row.id
    }

    @discardableResult
    func addWait() -> UUID {
        let row = EffectRow(isWait: true, duration: 200)
        effectRows.append(row)
        return row.id
    }

    /// Adds `effect` from the Effect Library: switches to effects and returns its step number, or `nil` when
    /// the pattern is full.
    func addFromLibrary(_ effect: XRCHapticEffect) -> Int? {
        guard canAddEffect else { return nil }
        mode = .effects
        addEffect(effect)
        return effectRows.count
    }

    /// Inserts a copy of the step at `index` after it.
    func duplicate(at index: Int) {
        switch mode {
        case .vibration:
            guard vibrationRows.indices.contains(index) else { return }
            let row = vibrationRows[index]
            vibrationRows.insert(VibrationRow(isPause: row.isPause, strength: row.strength, duration: row.duration),
                                 at: index + 1)
        case .effects:
            guard effectRows.indices.contains(index) else { return }
            let row = effectRows[index]
            effectRows.insert(EffectRow(isWait: row.isWait, effect: row.effect, duration: row.duration), at: index + 1)
        }
    }

    func remove(at offsets: IndexSet) {
        switch mode {
        case .vibration: vibrationRows.remove(atOffsets: offsets)
        case .effects: effectRows.remove(atOffsets: offsets)
        }
    }

    func move(from source: IndexSet, to destination: Int) {
        switch mode {
        case .vibration: vibrationRows.move(fromOffsets: source, toOffset: destination)
        case .effects: effectRows.move(fromOffsets: source, toOffset: destination)
        }
    }

    /// Removes every step of the current mode.
    func clear() {
        switch mode {
        case .vibration: vibrationRows = []
        case .effects: effectRows = []
        }
    }

    /// Steps to put in the editor, replacing those of their mode.
    enum Content {
        case vibrations([XRCHapticStep])
        case effects([XRCHapticEffectStep])

        /// A copy of `pattern`'s preferred version; `nil` if it has no version the editor can hold.
        init?(_ pattern: XRCHapticPattern) {
            if pattern.versions.first == .effects, let steps = pattern.effectSteps {
                self = .effects(steps)
            } else if let steps = pattern.steps {
                self = .vibrations(steps)
            } else {
                return nil
            }
        }

        init(_ example: Example) {
            switch example.mode {
            case .vibration: self = .vibrations(example.vibrations.map(\.step))
            case .effects: self = .effects(example.effects.map(\.step))
            }
        }

        /// The mode the steps go to.
        var mode: Mode {
            switch self {
            case .vibrations: .vibration
            case .effects: .effects
            }
        }
    }

    /// True if loading `content` would replace steps of the user's own: steps of its mode that are neither
    /// `content` itself nor an unchanged copy of an example or a ready-made pattern, which can be loaded again.
    func replacesEdits(with content: Content) -> Bool {
        switch content {
        case .vibrations(let steps):
            let current = vibrationRows.map(\.step)
            return !current.isEmpty && current != steps && !Self.readyMadeVibrations.contains(current)
        case .effects(let steps):
            let current = effectRows.map(\.step)
            return !current.isEmpty && current != steps && !Self.readyMadeEffects.contains(current)
        }
    }

    /// The steps of every example and ready-made pattern, as the editor loads them.
    private static let readyMade: [Content] = examples.map(Content.init) + XRCHapticPattern.predefined.compactMap(Content.init)
    private static let readyMadeVibrations: [[XRCHapticStep]] = readyMade.compactMap {
        if case .vibrations(let steps) = $0 { steps } else { nil }
    }
    private static let readyMadeEffects: [[XRCHapticEffectStep]] = readyMade.compactMap {
        if case .effects(let steps) = $0 { steps } else { nil }
    }

    /// Replaces the steps of the content's mode with a copy of it, and shows that mode.
    func load(_ content: Content) {
        switch content {
        case .vibrations(let steps):
            vibrationRows = steps.map(VibrationRow.init)
            mode = .vibration
        case .effects(let steps):
            effectRows = steps.map(EffectRow.init)
            mode = .effects
        }
    }

    /// Replaces the steps with a copy of `pattern`'s preferred version.
    func load(_ pattern: XRCHapticPattern) {
        if let content = Content(pattern) { load(content) }
    }

    /// Replaces the steps of the example's mode with a copy of it.
    func load(_ example: Example) {
        load(Content(example))
    }

    /// Starting points. Vibration examples hold no pause, so that any remote with vibration plays them.
    static let examples: [Example] = [
        Example(name: "Ramp Up", summary: "Light, medium, then strong", mode: .vibration,
                vibrations: [VibrationRow(strength: .light, duration: 300), VibrationRow(strength: .medium, duration: 300),
                             VibrationRow(strength: .strong, duration: 300)], effects: []),
        Example(name: "Fade Out", summary: "Strong, medium, then light", mode: .vibration,
                vibrations: [VibrationRow(strength: .strong, duration: 300), VibrationRow(strength: .medium, duration: 300),
                             VibrationRow(strength: .light, duration: 300)], effects: []),
        Example(name: "Knock Knock", summary: "Two pairs of clicks", mode: .effects, vibrations: [],
                effects: [EffectRow(effect: .strongClick), EffectRow(isWait: true, duration: 120),
                          EffectRow(effect: .strongClick), EffectRow(isWait: true, duration: 500),
                          EffectRow(effect: .strongClick), EffectRow(isWait: true, duration: 120),
                          EffectRow(effect: .strongClick)]),
        Example(name: "Heartbeat", summary: "Two beats", mode: .effects, vibrations: [],
                effects: (XRCHapticPattern.heartbeat.effectSteps ?? []).map(EffectRow.init)),
    ]

    // MARK: Timeline

    var timeline: [HapticTimelineSegment] {
        switch mode {
        case .vibration: HapticTimelineSegment.segments(vibrationRows.map(\.step))
        case .effects: HapticTimelineSegment.segments(effectRows.map(\.step))
        }
    }
}

extension HapticEditor.VibrationRow {
    init(_ step: XRCHapticStep) {
        let milliseconds = step.duration.milliseconds
        switch step.kind {
        case .vibration(let strength): self.init(strength: strength, duration: milliseconds)
        case .pause: self.init(isPause: true, duration: milliseconds)
        @unknown default: self.init(duration: milliseconds)
        }
    }
}

extension HapticEditor.EffectRow {
    init(_ step: XRCHapticEffectStep) {
        switch step.kind {
        case .effect(let effect): self.init(effect: effect)
        case .wait: self.init(isWait: true, duration: step.duration?.milliseconds ?? 100)
        @unknown default: self.init()
        }
    }
}

/// One block of a pattern's timeline.
struct HapticTimelineSegment: Identifiable, Hashable {
    enum Kind: Hashable {
        case vibration(XRCVibration.Strength)
        case pause
        case effect(XRCHapticEffect)
        case wait
        /// The weak step firmware 2.1.x adds after vibration steps.
        case finalPulse
    }

    /// The step's index; the step count for the final pulse.
    let id: Int
    let kind: Kind
    /// Nominal length; `nil` for an effect whose length isn't documented.
    let duration: Duration?

    /// The step's number, from 1; `nil` for the final pulse, which isn't a step of the pattern.
    var number: Int? { kind == .finalPulse ? nil : id + 1 }

    /// The length drawn: the nominal one, or a placeholder for an unknown one.
    var drawnMilliseconds: Int { duration?.milliseconds ?? Self.unknownPlaceholder }
    static let unknownPlaceholder = 80

    static func segments(_ steps: [XRCHapticStep], finalPulse: Duration? = nil) -> [HapticTimelineSegment] {
        var segments: [HapticTimelineSegment] = steps.enumerated().map { index, step in
            switch step.kind {
            case .vibration(let strength): HapticTimelineSegment(id: index, kind: .vibration(strength), duration: step.duration)
            default: HapticTimelineSegment(id: index, kind: .pause, duration: step.duration)
            }
        }
        if let finalPulse, !steps.isEmpty {
            segments.append(HapticTimelineSegment(id: steps.count, kind: .finalPulse, duration: finalPulse))
        }
        return segments
    }

    static func segments(_ steps: [XRCHapticEffectStep]) -> [HapticTimelineSegment] {
        steps.enumerated().map { index, step in
            switch step.kind {
            case .effect(let effect): HapticTimelineSegment(id: index, kind: .effect(effect), duration: step.duration)
            default: HapticTimelineSegment(id: index, kind: .wait, duration: step.duration)
            }
        }
    }

    /// The timeline of the version `version` of `pattern`.
    static func segments(of pattern: XRCHapticPattern, version: XRCHapticPlayback.Version?,
                         finalPulse: Duration?) -> [HapticTimelineSegment] {
        switch version ?? pattern.versions.first {
        case .effects: segments(pattern.effectSteps ?? [])
        default: segments(pattern.steps ?? [], finalPulse: finalPulse)
        }
    }

    /// The segment that should be playing `elapsed` after the playback started, from nominal lengths: an
    /// estimate, since no firmware reports its progress. An effect of unknown length stays current until
    /// the end, since when it ends isn't known. `nil` once every known length has passed.
    static func estimatedSegment(at elapsed: Duration, in segments: [HapticTimelineSegment]) -> Int? {
        var start = Duration.zero
        for segment in segments {
            guard let duration = segment.duration else { return segment.id }
            if elapsed < start + duration { return segment.id }
            start += duration
        }
        return nil
    }
}
#endif
