#if os(iOS)
import Foundation
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

@MainActor
struct HapticEditorTests {
    @Test func startsEmptyWithoutAProblem() {
        let editor = HapticEditor()
        #expect(editor.isEmpty)
        #expect(editor.pattern == nil)
        #expect(editor.problem == nil)
        #expect(editor.stepsDuration == nil)
        editor.mode = .effects
        #expect(editor.isEmpty && editor.problem == nil)
    }

    @Test func examplesAreValidAndVibrationExamplesHaveNoPause() throws {
        let editor = HapticEditor()
        for example in HapticEditor.examples {
            editor.load(example)
            #expect(editor.mode == example.mode)
            #expect(editor.problem == nil, "\(example.name)")
            #expect(!editor.hasPauses, "\(example.name)")
        }
        editor.load(try #require(HapticEditor.examples.first { $0.name == "Ramp Up" }))
        #expect(editor.pattern?.duration == .nominal(.milliseconds(900)))
    }

    @Test func addRemoveDuplicateAndReorderSteps() {
        let editor = HapticEditor()
        editor.addVibration()
        editor.addVibration()
        editor.addPause()
        editor.addVibration()
        #expect(editor.vibrationRows.count == 4)
        #expect(editor.hasPauses)
        editor.move(from: [2], to: 0)
        #expect(editor.vibrationRows.first?.isPause == true)
        editor.remove(at: [0])
        #expect(!editor.hasPauses)
        editor.vibrationRows[0].strength = .strong
        editor.duplicate(at: 0)
        #expect(editor.vibrationRows.count == 4)
        #expect(editor.vibrationRows[1].strength == .strong)
        #expect(editor.vibrationRows[1].id != editor.vibrationRows[0].id)
        #expect(editor.timeline.map(\.number) == [1, 2, 3, 4])
        editor.clear()
        #expect(editor.isEmpty)
    }

    @Test func invalidStepsAreExplainedNeverRounded() {
        let editor = HapticEditor()
        editor.addVibration()
        editor.addPause()
        editor.vibrationRows[0].duration = 30
        #expect(editor.pattern == nil)
        #expect(editor.problem == "A vibration must be a multiple of 20 ms: 30 ms isn't (20 or 40 ms would be).")
        editor.vibrationRows[0].duration = 40
        editor.vibrationRows[1].duration = 20
        #expect(editor.problem == "A pause lasts at least 40 ms.")
    }

    @Test func limitsAreCountedAndShown() {
        let editor = HapticEditor()
        editor.vibrationRows = [.init(duration: 1300)]
        #expect(editor.usage.used == 2)
        #expect(editor.usage.limit == 50)
        editor.mode = .effects
        for _ in 0..<8 { editor.addEffect() }
        #expect(!editor.canAddStep)
        editor.addWait()
        #expect(editor.problem == "An effect pattern holds at most 8 steps, waits included, not 9.")
    }

    @Test func theLibraryAddsEffectsUntilThePatternIsFull() {
        let editor = HapticEditor()
        editor.addVibration()
        #expect(editor.addFromLibrary(.softBump) == 1)
        #expect(editor.mode == .effects)
        #expect(editor.effectRows.last?.effect == .softBump)
        // The vibration steps stay, for when the user switches back.
        #expect(editor.vibrationRows.count == 1)
        for step in 2...8 { #expect(editor.addFromLibrary(.strongClick) == step) }
        #expect(editor.addFromLibrary(.strongClick) == nil)
        #expect(editor.effectRows.count == 8)
    }

    @Test func loadingAPredefinedPatternCopiesItsPreferredVersion() {
        let editor = HapticEditor()
        editor.load(.heartbeat)
        #expect(editor.mode == .effects)
        #expect(editor.effectRows.map(\.step) == XRCHapticPattern.heartbeat.effectSteps)
        editor.load(.longPulse)
        #expect(editor.mode == .vibration)
        #expect(editor.vibrationRows.map(\.step) == XRCHapticPattern.longPulse.steps)
    }

    /// Opening a ready-made pattern or an example asks first only when it would lose edits: steps of the same
    /// kind that differ from the ones loaded. The other kind's steps are kept.
    @Test func loadingTellsWhenItWouldReplaceEdits() throws {
        let editor = HapticEditor()
        let heartbeat = try #require(HapticEditor.Content(.heartbeat))
        #expect(heartbeat.mode == .effects)
        #expect(!editor.replacesEdits(with: heartbeat))
        editor.load(heartbeat)
        // The same steps again: nothing would be lost.
        #expect(!editor.replacesEdits(with: heartbeat))
        editor.effectRows.removeLast()
        #expect(editor.replacesEdits(with: heartbeat))
        // A vibration pattern replaces only vibration steps, and there are none.
        let longPulse = try #require(HapticEditor.Content(.longPulse))
        #expect(longPulse.mode == .vibration)
        #expect(!editor.replacesEdits(with: longPulse))
        editor.load(longPulse)
        #expect(editor.mode == .vibration)
        #expect(editor.effectRows.count == (XRCHapticPattern.heartbeat.effectSteps?.count ?? 0) - 1)

        // An unchanged copy of a ready-made pattern can be loaded again: nothing would be lost.
        let rampUp = try #require(HapticEditor.examples.first { $0.name == "Ramp Up" })
        let fadeOut = HapticEditor.Content(try #require(HapticEditor.examples.first { $0.name == "Fade Out" }))
        #expect(!editor.replacesEdits(with: HapticEditor.Content(rampUp)))
        editor.load(rampUp)
        #expect(!editor.replacesEdits(with: fadeOut))
        editor.vibrationRows[0].strength = .strong
        #expect(editor.replacesEdits(with: fadeOut))
        #expect(editor.replacesEdits(with: HapticEditor.Content(rampUp)))
    }

    /// Loading never changes the original: the editor holds its own copy.
    @Test func editingALoadedPatternLeavesTheOriginalUnchanged() throws {
        let editor = HapticEditor()
        let original = XRCHapticPattern.heartbeat
        editor.load(original)
        editor.effectRows[0].effect = .softBump
        editor.addWait()
        #expect(XRCHapticPattern.heartbeat == original)
        #expect(editor.effectRows.map(\.step) != original.effectSteps)
    }

    @Test func timelineMarksUnknownLengthsAndTheEndPulse() {
        let segments = HapticTimelineSegment.segments(of: .success, version: .effects, finalPulse: nil)
        #expect(segments.allSatisfy { $0.duration == nil })
        #expect(segments.allSatisfy { $0.drawnMilliseconds == HapticTimelineSegment.unknownPlaceholder })
        let steps = HapticTimelineSegment.segments(of: .success, version: .vibrationSteps, finalPulse: .milliseconds(20))
        #expect(steps.last?.kind == .finalPulse)
        #expect(steps.last?.number == nil)
        #expect(steps.compactMap(\.duration).reduce(.zero, +) == .milliseconds(280))
        #expect(HapticTimelineSegment.segments([], finalPulse: .milliseconds(20)).isEmpty)
    }

    @Test func thePlayingStepIsEstimatedFromNominalLengths() {
        let segments = HapticTimelineSegment.segments(
            [.vibrate(.light, for: .milliseconds(100)), .vibrate(.strong, for: .milliseconds(200))],
            finalPulse: .milliseconds(20))
        #expect(HapticTimelineSegment.estimatedSegment(at: .zero, in: segments) == 0)
        #expect(HapticTimelineSegment.estimatedSegment(at: .milliseconds(99), in: segments) == 0)
        #expect(HapticTimelineSegment.estimatedSegment(at: .milliseconds(100), in: segments) == 1)
        #expect(HapticTimelineSegment.estimatedSegment(at: .milliseconds(305), in: segments) == 2)
        #expect(HapticTimelineSegment.estimatedSegment(at: .milliseconds(320), in: segments) == nil)
        // An effect of unknown length stays current: when it ends isn't known.
        let effects = HapticTimelineSegment.segments([.effect(.strongClick), .wait(.milliseconds(100))])
        #expect(HapticTimelineSegment.estimatedSegment(at: .seconds(5), in: effects) == 0)
    }

    @Test func hapticErrorsExplainBusyAndPauses() {
        #expect(XRCError.busy.hapticExplanation.contains("queues nothing"))
        #expect(XRCError.unsupported(.vibrationPauses).hapticExplanation.contains("no silent level"))
        #expect(XRCFeature.allCases.allSatisfy { !$0.title.isEmpty })
    }
}

/// The length shown for a vibration: what the slider gives, what the remote receives, and the 20 ms the
/// firmware 2.1.x adds after the last step (not added by XRCDemo or XRCKit, not a rounding).
@MainActor
struct VibrationLengthTests {
    @Test(arguments: [100, 500, 1000, 1500, 2000])
    func aVibrationPlaysItsLengthThenTheFirmwaresEndPulse(milliseconds: Int) async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 20))
        model.vibrationStrength = .strong
        model.vibrationDuration = Double(milliseconds)

        let vibration = try #require(model.vibration)
        #expect(vibration.duration == .milliseconds(milliseconds))
        let pattern = XRCHapticPattern(vibration)
        #expect(pattern.duration == .nominal(.milliseconds(milliseconds)))
        #expect(remote.haptics.capabilities.finalPulse == .milliseconds(20))
        #expect(remote.haptics.expectedDuration(of: pattern) == .nominal(.milliseconds(milliseconds + 20)))

        try await simulator.run { await model.vibrate() }
        #expect(model.hapticError == nil)
        let played = try #require(virtual.playbacks.last)
        guard case .vibration(let steps) = played.content else {
            Issue.record("expected vibration steps, got \(played.content)")
            return
        }
        // The bytes hold exactly the chosen length, at most 1.28 s per byte, all at the chosen strength.
        #expect(steps.reduce(Duration.zero) { $0 + $1.duration } == .milliseconds(milliseconds))
        #expect(steps.count == (milliseconds + 1279) / 1280)
        #expect(Set(steps.map(\.strength)).count == 1)
        // The remote plays them, then its own 20 ms step: the playback lasts 20 ms more.
        #expect(played.length == .known(.milliseconds(milliseconds + 20)))
        #expect(remote.haptics.current?.expectedDuration == .nominal(.milliseconds(milliseconds + 20)))
    }
}
#endif
