#if os(iOS)
import SwiftUI
import XRCKit

/// Rotation Lab: the angle the remote turned since the last reset, and the turns XRCKit's turn detector
/// recognizes, with the same sensitivities as the Turns section.
///
/// The lab measures only while this page is shown (``RotationLabModel/isShown``, set by the Motion tab's
/// navigation); Motion's own readings pause meanwhile and its switches stay as they were.
struct RotationLabScreen: View {
    @Bindable var lab: RotationLabModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The app's own toolbar item (for example a virtual remote's controls): the lab is used with the remote.
    @Environment(\.dashboardToolbarItem) private var hostItem

    var body: some View {
        List {
            measureSection
            detectionSection
            resultsSection
        }
        .navigationTitle("Rotation Lab")
        .toolbar {
            if let hostItem {
                ToolbarItem(placement: .topBarTrailing) {
                    hostItem
                }
            }
        }
    }

    // MARK: Angle

    private var measureSection: some View {
        Section {
            if let reason = lab.unavailableReason {
                Label(reason, systemImage: lab.exclusiveOperation == nil ? "exclamationmark.triangle.fill" : "lock.fill")
                    .foregroundStyle(.orange)
            }
            RotationDial(lab: lab)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout())
            layout {
                RotationStateBadge(lab: lab)
                Spacer(minLength: 0)
                resetButton
            }
            .listRowBackground(Color.clear)
        } footer: {
            Text("Lay the remote flat and turn it. Seen from above, clockwise is positive.")
        }
    }

    private var resetButton: some View {
        Button("Reset", systemImage: "scope") { lab.reset() }
            .secondaryAction()
            .disabled(!lab.isMeasuring)
    }

    // MARK: Detection

    private var detectionSection: some View {
        Section {
            Picker("Sensitivity", selection: $lab.sensitivity) {
                ForEach(MotionMonitor.TurnProfile.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text("Turn Detection")
        } footer: {
            Text("The same detection as Turns. Strict ignores more handling; Sensitive also catches small turns.")
        }
    }

    // MARK: Results

    private var resultsSection: some View {
        Section {
            TurnCount(direction: .clockwise, count: lab.counts.clockwise)
            TurnCount(direction: .counterclockwise, count: lab.counts.counterclockwise)
            if lab.results.isEmpty {
                Text("No turns yet. Make a quarter or half turn, then pause.")
                    .foregroundStyle(.secondary)
            }
            ForEach(lab.results) { result in
                RotationResultRow(result: result)
            }
            if !lab.results.isEmpty {
                Button("Clear", systemImage: "trash", role: .destructive) { lab.clearResults() }
            }
        } header: {
            Text("Recognized Turns")
        } footer: {
            Text("Detected angles are estimates.")
        }
    }
}

/// Still, Moving, a turn under way, or the lab's other states. Reads only the state, never the angle.
private struct RotationStateBadge: View {
    let lab: RotationLabModel

    var body: some View {
        if !lab.isMeasuring {
            StatusBadge(title: "Not measuring", symbol: "pause.circle", tint: .secondary)
        } else if lab.calibration == .measuring {
            SensorStatusBadge(.calibrating)
        } else if let gesture = lab.current {
            StatusBadge(title: "Turn under way", symbol: gesture.direction.symbol, tint: gesture.direction.tint)
        } else {
            SensorStatusBadge(lab.isStill ? .still : .moving)
        }
    }
}

/// How many turns were recognized one way.
private struct TurnCount: View {
    let direction: XRCTurn.Direction
    let count: Int

    var body: some View {
        LabeledContent {
            Text(count, format: .number)
                .monospacedDigit()
        } label: {
            Label {
                Text(direction.title)
            } icon: {
                Image(systemName: direction.symbol)
                    .foregroundStyle(direction.tint)
            }
        }
    }
}

/// One recognized turn: its direction and size, angle and duration.
private struct RotationResultRow: View {
    let result: RotationLabModel.Result

    var body: some View {
        let turn = result.turn
        // LabeledContent stacks the two at large text sizes.
        LabeledContent {
            // The detector's own estimate, not the dial's measure.
            Text("≈ \(Int(turn.angle.rounded()))° · \(Self.seconds(turn.duration))")
                .monospacedDigit()
        } label: {
            Label {
                Text(Self.title(turn))
            } icon: {
                Image(systemName: turn.direction.symbol)
                    .foregroundStyle(turn.direction.tint)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.title(turn))
        .accessibilityValue("About \(Int(turn.angle.rounded())) degrees, in \(Self.seconds(turn.duration, spoken: true))")
    }

    static func title(_ turn: XRCTurn) -> String {
        let size = switch turn.size {
        case .quarter: "Quarter turn"
        case .half: "Half turn"
        case .other: "Turn"
        }
        return "\(size) \(turn.direction)"
    }

    static func seconds(_ duration: Duration, spoken: Bool = false) -> String {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) * 1e-18
        return String(format: spoken ? "%.1f seconds" : "%.1f s", seconds)
    }
}

extension RotationLabModel {
    /// Whether the dial shows a measure: the streams are open and nothing prevents readings (a remote that
    /// isn't connected sends none).
    var isMeasuring: Bool { isRunning && unavailableReason == nil }
}
#endif
