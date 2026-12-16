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
            case .vibration: "Vibration Steps"
            case .effects: "Library Effects"
            }
        }
    }

    struct VibrationRow: Identifiable, Hashable {
        let id = UUID()
        var isPause = false
        var strength: XRCVibration.Strength = .medium
        /// Milliseconds.
        var duration = 100

        var step: XRCHapticStep {
            isPause ? .pause(.milliseconds(duration)) : .vibrate(strength, for: .milliseconds(duration))
        }
    }

    struct EffectRow: Identifiable, Hashable {
        let id = UUID()
        var isWait = false
        var effect: XRCHapticEffect = .strongClick
        /// Milliseconds, for a wait.
        var duration = 100

        var step: XRCHapticEffectStep {
            isWait ? .wait(.milliseconds(duration)) : .effect(effect)
        }
    }

    var mode: Mode = .vibration
    var vibrationRows: [VibrationRow] = [
        VibrationRow(strength: .strong, duration: 400),
        VibrationRow(strength: .light, duration: 100),
        VibrationRow(strength: .strong, duration: 100),
    ]
    var effectRows: [EffectRow] = [
        EffectRow(effect: .strongClick),
        EffectRow(isWait: true, duration: 150),
        EffectRow(effect: .softBump),
    ]

    /// The edited pattern, if XRCKit accepts it.
    var pattern: XRCHapticPattern? { try? makePattern() }

    /// Why XRCKit refuses the pattern, in its words.
    var problem: String? {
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

    var rowCount: Int { mode == .vibration ? vibrationRows.count : effectRows.count }

    // MARK: Editing

    func addVibration() { vibrationRows.append(VibrationRow()) }
    func addPause() { vibrationRows.append(VibrationRow(isPause: true, duration: 100)) }
    func addEffect(_ effect: XRCHapticEffect = .strongClick) { effectRows.append(EffectRow(effect: effect)) }
    func addWait() { effectRows.append(EffectRow(isWait: true, duration: 100)) }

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

    /// Replaces the steps with a copy of `pattern`'s preferred version.
    func load(_ pattern: XRCHapticPattern) {
        if pattern.versions.first == .effects, let steps = pattern.effectSteps {
            effectRows = steps.map(EffectRow.init)
            mode = .effects
        } else if let steps = pattern.steps {
            vibrationRows = steps.map(VibrationRow.init)
            mode = .vibration
        }
    }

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

    let id: Int
    let kind: Kind
    /// Nominal length; `nil` for an effect whose length isn't documented.
    let duration: Duration?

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
        if let finalPulse {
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
}
