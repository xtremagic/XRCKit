import Foundation
import Testing
import XRCKit
@testable import XRCDemo

@MainActor
struct HapticEditorTests {
    @Test func defaultPatternsAreValid() throws {
        let editor = HapticEditor()
        #expect(editor.problem == nil)
        let vibration = try #require(editor.pattern)
        #expect(vibration.duration == .nominal(.milliseconds(600)))
        editor.mode = .effects
        #expect(editor.problem == nil)
        #expect(editor.pattern?.duration == .atLeast(.milliseconds(150)))
    }

    @Test func addRemoveAndReorderSteps() {
        let editor = HapticEditor()
        editor.addPause()
        editor.addVibration()
        #expect(editor.vibrationRows.count == 5)
        #expect(editor.hasPauses)
        editor.move(from: [3], to: 0)
        #expect(editor.vibrationRows.first?.isPause == true)
        editor.remove(at: [0])
        #expect(!editor.hasPauses)
        #expect(editor.vibrationRows.count == 4)
        #expect(editor.timeline.count == 4)
    }

    @Test func invalidStepsAreExplainedNeverRounded() {
        let editor = HapticEditor()
        editor.vibrationRows[0].duration = 30
        #expect(editor.pattern == nil)
        #expect(editor.problem == "A vibration must be a multiple of 20 ms: 30 ms isn't (20 or 40 ms would be).")
        editor.vibrationRows[0].duration = 40
        editor.vibrationRows[1].isPause = true
        editor.vibrationRows[1].duration = 20
        #expect(editor.problem == "A pause lasts at least 40 ms.")
    }

    @Test func limitsAreCountedAndShown() {
        let editor = HapticEditor()
        editor.vibrationRows = [.init(duration: 1300)]
        #expect(editor.usage.used == 2)
        #expect(editor.usage.limit == 50)
        editor.mode = .effects
        editor.effectRows = []
        for _ in 0..<8 { editor.addEffect() }
        #expect(!editor.canAddStep)
        editor.addWait()
        #expect(editor.problem == "An effect pattern holds at most 8 steps, waits included, not 9.")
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

    @Test func timelineMarksUnknownLengths() {
        let segments = HapticTimelineSegment.segments(of: .success, version: .effects, finalPulse: nil)
        #expect(segments.allSatisfy { $0.duration == nil })
        #expect(segments.allSatisfy { $0.drawnMilliseconds == HapticTimelineSegment.unknownPlaceholder })
        let steps = HapticTimelineSegment.segments(of: .success, version: .vibrationSteps, finalPulse: .milliseconds(20))
        #expect(steps.last?.kind == .finalPulse)
        #expect(steps.compactMap(\.duration).reduce(.zero, +) == .milliseconds(280))
    }

    @Test func hapticErrorsExplainBusyAndPauses() {
        #expect(XRCError.busy.hapticExplanation.contains("queues nothing"))
        #expect(XRCError.unsupported(.vibrationPauses).hapticExplanation.contains("no silent level"))
        #expect(XRCFeature.allCases.allSatisfy { !$0.title.isEmpty })
    }
}
