#if DEBUG
import Charts
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers
import XRCKit

/// EXPERIMENTAL, Debug builds only. The remote's relative orientation around the vertical, followed
/// continuously by ``RelativeOrientationTracker``; turns recognized by ``RotationGestureDetector``; and the
/// Motion Recorder for the measurement campaign.
struct RotationLabScreen: View {
    @Bindable var lab: RotationLab
    var calibration: CalibrationSession?
    @State private var isShowingSettings = false

    var body: some View {
        List {
            Section {
                RotationDial(lab: lab)
                    .frame(height: 290)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                controls
                    .listRowBackground(Color.clear)
            } footer: {
                Text("Seen from above; 0° is the reference. The needle follows every movement of the remote, continuously; Reset Orientation makes its current position 0°. The counters count the gestures the detector recognized.")
            }

            Section {
                ValueRow(title: "Orientation", value: lab.isRunning ? Self.degrees(lab.orientation.wrapped) : "—")
                ValueRow(title: "Turned since reset", value: lab.isRunning ? Self.degrees(lab.orientation.angle) : "—")
                ValueRow(title: "Last gesture", value: lastGestureText)
                if lab.interruptions > 0 {
                    ValueRow(title: "Readings interrupted", value: "\(lab.interruptions)×", valueStyle: .primary)
                }
            } header: {
                Text("Orientation")
            } footer: {
                Text("A relative estimate from the gyroscope, never a heading: the remote has no compass. It drifts slowly and loses what's turned while readings stop (counted above as interruptions). At rest, the gyroscope's offset is learned and speeds below 3 °/s are ignored, so the needle stays put. Experimental: the detector's thresholds aren't calibrated yet.")
            }

            Section {
                Toggle(isOn: $lab.isRunning) {
                    Label("Detect Turns", systemImage: "gyroscope")
                }
                ValueRow(title: "Up direction", value: lab.hasGravity ? "From the accelerometer" : "Assumed screen up")
                ValueRow(title: "Gyroscope offset", value: abs(lab.bias) < 0.05 ? "0.0 °/s" : String(format: "%+.1f °/s", lab.bias))
                Button("Detector Settings…", systemImage: "slider.horizontal.3") { isShowingSettings = true }
                NavigationLink {
                    MotionRecorderScreen(lab: lab)
                } label: {
                    Label("Motion Recorder", systemImage: "record.circle")
                }
                if let calibration {
                    NavigationLink {
                        GuidedCalibrationScreen(session: calibration)
                    } label: {
                        Label("Guided Calibration", systemImage: "scope")
                    }
                }
            } header: {
                Text("Detector")
            } footer: {
                Text("Uses the accelerometer for the up direction and the gyroscope for the turn: both stream while Detect Turns is on, and turning it on sets a new reference. The offset is the gyroscope's reading at rest, learned while the remote is still.")
            }

            Section {
                if lab.events.isEmpty {
                    Text("No turn yet.").foregroundStyle(.secondary)
                }
                ForEach(lab.events) { detected in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(detected.event.size.title) \(detected.event.direction.title.lowercased())")
                            Text(detected.event.summary).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: detected.event.direction.symbol)
                    }
                }
                if !lab.events.isEmpty || !lab.rejections.isEmpty {
                    Button("Clear", role: .destructive) { lab.clearEvents() }
                }
            } header: {
                Text("Events")
            }

            if !lab.rejections.isEmpty {
                Section {
                    ForEach(lab.rejections.prefix(10)) { rejected in
                        let r = rejected.rejection
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.reason.rawValue.capitalized(with: nil))
                            Text("\(r.direction.title), \(Int(r.angle.rounded()))° in \(Int(((r.end - r.start) * 1000).rounded())) ms")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Rejected Movements")
                } footer: {
                    Text("Movements that started like a turn but made no event, and why. Useful to tune the settings.")
                }
            }
        }
        .navigationTitle("Rotation Lab")
        .sheet(isPresented: $isShowingSettings) {
            DetectorSettingsSheet(settings: $lab.settings)
        }
    }

    private var controls: some View {
        HStack {
            StatusBadge(title: "\(lab.count(.counterclockwise))", symbol: "arrow.counterclockwise", tint: .blue)
                .accessibilityLabel("\(lab.count(.counterclockwise)) counterclockwise turns")
            Spacer()
            Button("Reset Orientation", systemImage: "scope") { lab.resetOrientation() }
                .labelStyle(.titleOnly)
                .lineLimit(1)
                .buttonStyle(.bordered)
                .disabled(!lab.isRunning)
            Spacer()
            StatusBadge(title: "\(lab.count(.clockwise))", symbol: "arrow.clockwise", tint: .orange)
                .accessibilityLabel("\(lab.count(.clockwise)) clockwise turns")
        }
    }

    private var lastGestureText: String {
        guard let event = lab.lastEvent?.event else { return "None yet" }
        return "\(event.size.title) \(event.direction.title.lowercased()), \(Int(event.angle.rounded()))°"
    }

    /// Signed degrees, positive clockwise; no sign for 0 and 180.
    static func degrees(_ value: Double) -> String {
        let rounded = value.rounded()
        return rounded == 0 || abs(rounded) == 180 ? "\(Int(abs(rounded)))°" : String(format: "%+.0f°", rounded)
    }
}

/// A dial seen from above: the needle at the remote's relative orientation, moving continuously; the arc
/// swept by the gesture under way; the orientation, speed and state in the middle; the last recognized
/// gesture flashes.
private struct RotationDial: View {
    let lab: RotationLab
    /// The needle's angle on screen, degrees clockwise from the top, never wrapped: going from 359° to 0°
    /// adds 1°, so the needle never spins back the long way.
    @State private var needle: Double = 0
    @State private var shownEvent: RotationLab.DetectedEvent?

    private var tint: Color {
        let direction = lab.gesture?.direction ?? shownEvent?.event.direction
        return direction == .clockwise ? .orange : direction == .counterclockwise ? .blue : .secondary
    }

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(.secondary.opacity(0.25), lineWidth: 2)
                .frame(width: 230, height: 230)
            ForEach([0, 90, 180, 270], id: \.self) { mark in
                Capsule()
                    .fill(.secondary.opacity(0.5))
                    .frame(width: 2, height: 12)
                    .offset(y: -103)
                    .rotationEffect(.degrees(Double(mark)))
            }
            // Outside the circle, clear of the needle.
            ForEach([(0, "0°"), (90, "+90°"), (180, "180°"), (270, "−90°")], id: \.0) { mark, title in
                let radians = Double(mark) * .pi / 180
                Text(title)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .offset(x: sin(radians) * 138, y: -cos(radians) * 129)
            }
            ZStack {
                // The gesture under way: from where it began to the needle.
                if let gesture = lab.gesture {
                    ArcShape(start: needle + gesture.angle, end: needle)
                        .stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .padding(18)
                        .transition(.opacity)
                }
                Image(systemName: "arrow.up")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(tint)
                    .offset(y: -74)
                    .rotationEffect(.degrees(needle))
            }
            .frame(width: 230, height: 230)
            .animation(.smooth(duration: 0.15), value: needle)
            .animation(.easeOut(duration: 0.2), value: lab.gesture == nil)
            VStack(spacing: 2) {
                Image(systemName: shownEvent?.event.direction.symbol ?? "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tint)
                    .symbolEffect(.bounce, value: shownEvent?.id)
                    .opacity(shownEvent == nil ? 0 : 1)
                Text(lab.isRunning ? RotationLabScreen.degrees(lab.orientation.wrapped) : "—")
                    .font(.system(size: 36, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: lab.orientation.wrapped))
                Text(speedText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(stateText).font(.caption).foregroundStyle(.secondary)
            }
            .frame(width: 140)
        }
        .frame(width: 300, height: 280)
        .onAppear {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { needle = lab.orientation.angle }
        }
        .onChange(of: lab.orientation) { old, new in
            // Within a reference the needle follows the angle turned; a new reference takes the short way.
            needle += new.epoch == old.epoch ? new.angle - old.angle
                : RelativeOrientationTracker.wrapped(new.angle - old.angle)
        }
        .onChange(of: lab.lastEvent) { _, event in
            guard let event else { return }
            shownEvent = event
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if shownEvent?.id == event.id {
                    withAnimation(.easeOut(duration: 0.3)) { shownEvent = nil }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Relative orientation")
        .accessibilityValue(lab.isRunning ? "\(RotationLabScreen.degrees(lab.orientation.wrapped)), \(stateText)" : "Off")
    }

    /// Speed shown positive clockwise, as the needle turns.
    private var speedText: String {
        guard lab.isRunning else { return "— °/s" }
        let clockwise = lab.orientationRate.rounded()
        return clockwise == 0 ? "0 °/s" : String(format: "%+.0f °/s", clockwise)
    }

    private var stateText: String {
        guard lab.isRunning else { return "Off" }
        if let shownEvent { return shownEvent.event.size.title }
        if let gesture = lab.gesture { return gesture.direction.title }
        return lab.isAtRest ? "At rest" : "Moving"
    }
}

/// An arc between two angles on the dial, degrees clockwise from the top, at most one turn shown.
private struct ArcShape: Shape {
    var start: Double
    var end: Double

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(start, end) }
        set { (start, end) = (newValue.first, newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let from = max(end - 360, min(end + 360, start))
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2,
                    startAngle: .degrees(-90 + from), endAngle: .degrees(-90 + end), clockwise: end < from)
        return path
    }
}

private struct DetectorSettingsSheet: View {
    @Binding var settings: RotationGestureDetector.Settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Start and End") {
                    slider("Start speed", value: $settings.startRate, range: 20...200, step: 5, unit: "°/s")
                    slider("End speed", value: $settings.endRate, range: 5...100, step: 5, unit: "°/s")
                    slider("End hold", value: msBinding(\.endHold), range: 0...300, step: 10, unit: "ms")
                }
                Section("Acceptance") {
                    slider("Minimum angle", value: $settings.minimumAngle, range: 10...180, step: 5, unit: "°")
                    slider("Minimum peak speed", value: $settings.minimumPeakRate, range: 30...400, step: 10, unit: "°/s")
                    slider("Minimum flatness", value: percentBinding(\.minimumFlatness), range: 0...100, step: 5, unit: "%")
                    slider("Longest turn", value: msBinding(\.maximumDuration), range: 500...4000, step: 100, unit: "ms")
                }
                Section {
                    slider("Pause after an event", value: msBinding(\.refractory), range: 0...1500, step: 50, unit: "ms")
                } header: {
                    Text("One Event per Gesture")
                } footer: {
                    Text("No turn starts during this pause, so the hand's return doesn't make a second event.")
                }
                Section {
                    Button("Restore Defaults") { settings = RotationGestureDetector.Settings() }
                }
            }
            .navigationTitle("Detector Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                        unit: String) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(title, value: "\(Int(value.wrappedValue.rounded())) \(unit)")
            Slider(value: value, in: range, step: step)
        }
    }

    private func msBinding(_ keyPath: WritableKeyPath<RotationGestureDetector.Settings, Double>) -> Binding<Double> {
        Binding(get: { settings[keyPath: keyPath] * 1000 }, set: { settings[keyPath: keyPath] = $0 / 1000 })
    }

    private func percentBinding(_ keyPath: WritableKeyPath<RotationGestureDetector.Settings, Double>) -> Binding<Double> {
        Binding(get: { settings[keyPath: keyPath] * 100 }, set: { settings[keyPath: keyPath] = $0 / 100 })
    }
}

// MARK: - Motion Recorder

/// The campaign: how many recordings of each gesture are planned.
private let campaignTargets: [MotionRecording.Label: Int] = [
    .clockwise: 10, .counterclockwise: 10, .lateral: 10, .ordinary: 10, .still: 3,
]

struct MotionRecorderScreen: View {
    @Bindable var lab: RotationLab
    @State private var selection: Set<UUID> = []
    @State private var isConfirmingDeleteAll = false

    var body: some View {
        List {
            recordSection
            campaignSection
            recordingsSection
        }
        .navigationTitle("Motion Recorder")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: CSVExport(recordings: lab.recordings), preview: SharePreview("XRC motion recordings"))
                    .disabled(lab.recordings.isEmpty)
            }
        }
        .confirmationDialog("Delete all recordings?", isPresented: $isConfirmingDeleteAll, titleVisibility: .visible) {
            Button("Delete All", role: .destructive) {
                lab.deleteAll()
                selection = []
            }
        }
    }

    private var recordSection: some View {
        Section {
            Picker("Gesture", selection: $lab.recordingLabel) {
                ForEach(MotionRecording.Label.allCases) { label in
                    Label(label.title, systemImage: label.symbol).tag(label)
                }
            }
            .disabled(lab.isRecording)
            TextField("Note (optional)", text: $lab.recordingNote)
                .disabled(lab.isRecording)
            if lab.isRecording {
                let gyro = lab.recordingSamples.count { $0.sensor == .gyroscope }
                let accel = lab.recordingSamples.count - gyro
                ValueRow(title: "Recording", value: "\(accel) accelerometer, \(gyro) gyroscope readings")
                Button {
                    lab.stopRecording(save: true)
                } label: {
                    Label("Stop and Save", systemImage: "stop.circle.fill")
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                Button("Discard", role: .destructive) { lab.stopRecording(save: false) }
            } else {
                Button {
                    lab.startRecording()
                } label: {
                    Label("Record", systemImage: "record.circle").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(lab.remote.connectionState != .connected)
            }
        } header: {
            Text("New Recording")
        } footer: {
            Text("Choose the gesture, tap Record, hold the remote still for a second, make ONE gesture, hold still again, then Stop. Raw readings in the remote's axes, timed when the iPhone receives them.")
        }
    }

    private var campaignSection: some View {
        Section {
            ForEach(MotionRecording.Label.allCases) { label in
                let done = lab.recordings.count { $0.label == label }
                let target = campaignTargets[label] ?? 0
                LabeledContent {
                    Text("\(done) / \(target)")
                        .monospacedDigit()
                        .foregroundStyle(done >= target ? .green : .secondary)
                } label: {
                    Label(label.title, systemImage: label.symbol)
                }
            }
            let summary = CampaignSummary(recordings: lab.recordings, settings: lab.settings)
            if !summary.rows.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("Gesture"); Text("Right"); Text("Missed"); Text("False")
                    }
                    .font(.caption.weight(.semibold))
                    ForEach(summary.rows) { row in
                        GridRow {
                            Text(row.label.title)
                            Text("\(row.correct)/\(row.recordings)")
                            Text(row.label.expected == nil ? "—" : "\(row.missed)")
                            Text("\(row.falseEvents)").foregroundStyle(row.falseEvents > 0 ? .red : .primary)
                        }
                        .font(.caption.monospacedDigit())
                    }
                }
            }
        } header: {
            Text("Campaign")
        } footer: {
            Text("10 clockwise and 10 counterclockwise turns, 10 lateral moves, 10 ordinary handlings and a few still periods. The table replays every recording through the current detector settings: Right = exactly the expected event (or none), Missed = turn without event, False = event in the wrong direction or where none was expected.")
        }
    }

    private var recordingsSection: some View {
        Section {
            if lab.recordings.isEmpty {
                Text("No recording yet.").foregroundStyle(.secondary)
            }
            ForEach(lab.recordings) { recording in
                HStack {
                    Button {
                        if selection.contains(recording.id) { selection.remove(recording.id) } else { selection.insert(recording.id) }
                    } label: {
                        Image(systemName: selection.contains(recording.id) ? "checkmark.circle.fill" : "circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(selection.contains(recording.id) ? "Selected for comparison" : "Select for comparison")
                    NavigationLink {
                        RecordingDetailScreen(lab: lab, recording: recording)
                    } label: {
                        RecordingRow(recording: recording, outputs: lab.analysis(of: recording))
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        selection.remove(recording.id)
                        lab.delete(recording)
                    }
                }
            }
            if selection.count >= 2 {
                NavigationLink {
                    RecordingComparisonScreen(recordings: lab.recordings.filter { selection.contains($0.id) },
                                              settings: lab.settings)
                } label: {
                    Label("Compare \(selection.count) Recordings", systemImage: "chart.xyaxis.line")
                }
            }
            if !lab.recordings.isEmpty {
                Button("Delete All Recordings…", role: .destructive) { isConfirmingDeleteAll = true }
            }
        } header: {
            Text("Recordings")
        } footer: {
            if let error = lab.storeError {
                Text("Couldn't save the recordings: \(error)").foregroundStyle(.red)
            } else {
                Text("Kept between launches on this iPhone. Select two or more to compare them; export them all as CSV with the Share button.")
            }
        }
    }
}

private struct RecordingRow: View {
    let recording: MotionRecording
    let outputs: [RotationGestureDetector.Output]

    var body: some View {
        let events = outputs.compactMap { if case .recognized(let e) = $0 { e } else { nil } }
        VStack(alignment: .leading, spacing: 2) {
            Label(recording.label.title, systemImage: recording.label.symbol)
            Text(recording.date.formatted(date: .omitted, time: .standard) + String(format: " · %.1f s", recording.duration)
                 + (recording.note.isEmpty ? "" : " · \(recording.note)"))
                .font(.caption).foregroundStyle(.secondary)
            Text(events.isEmpty ? "Detected: nothing" : "Detected: " + events.map { "\($0.direction.title) \(Int($0.angle.rounded()))°" }.joined(separator: ", "))
                .font(.caption)
                .foregroundStyle(verdictColor(events))
        }
    }

    private func verdictColor(_ events: [RotationGestureDetector.Event]) -> Color {
        if let expected = recording.label.expected {
            return events.count == 1 && events[0].direction == expected ? .green : .red
        }
        return events.isEmpty ? .green : .red
    }
}

struct RecordingDetailScreen: View {
    let lab: RotationLab
    let recording: MotionRecording

    var body: some View {
        let samples = recording.samples
        List {
            Section("Vertical Rotation Speed") {
                let rates = RotationGestureDetector.verticalRates(samples, settings: lab.settings)
                Chart {
                    ForEach(Array(rates.enumerated()), id: \.offset) { _, point in
                        LineMark(x: .value("Time", point.time), y: .value("°/s", -point.rate))
                    }
                    RuleMark(y: .value("Start", lab.settings.startRate)).foregroundStyle(.orange.opacity(0.4))
                    RuleMark(y: .value("Start", -lab.settings.startRate)).foregroundStyle(.blue.opacity(0.4))
                }
                .chartYAxisLabel("°/s, clockwise positive")
                .frame(height: 180)
            }
            Section {
                let angles = RelativeOrientationTracker.replay(samples)
                Chart {
                    ForEach(Array(angles.enumerated()), id: \.offset) { _, point in
                        LineMark(x: .value("Time", point.time), y: .value("°", point.angle))
                    }
                }
                .chartYAxisLabel("°, clockwise positive")
                .frame(height: 160)
                ValueRow(title: "Turned", value: angles.last.map { RotationLabScreen.degrees($0.angle) } ?? "—")
            } header: {
                Text("Relative Orientation")
            } footer: {
                Text("What the needle would show, from 0° at the first reading. On a still recording, the change is the drift.")
            }
            Section("Gyroscope") { axesChart(samples.filter { $0.sensor == .gyroscope }, unit: "°/s") }
            Section("Accelerometer") { axesChart(samples.filter { $0.sensor == .accelerometer }, unit: "g") }
            Section("Detector, Current Settings") {
                let outputs = lab.analysis(of: recording)
                if outputs.isEmpty { Text("Nothing started.").foregroundStyle(.secondary) }
                ForEach(Array(outputs.enumerated()), id: \.offset) { _, output in
                    switch output {
                    case .began(let direction, let time):
                        Text(String(format: "%.2f s: began %@", time, direction.title.lowercased()))
                    case .recognized(let event):
                        Text(String(format: "%.2f s: ", event.end) + event.summary).foregroundStyle(.green)
                    case .rejected(let r):
                        Text(String(format: "%.2f s: rejected, %@ (%d°)", r.end, r.reason.rawValue, Int(r.angle.rounded())))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Section("Readings") {
                ValueRow(title: "Gesture", value: recording.label.title)
                ValueRow(title: "Accelerometer", value: stats(.accelerometer))
                ValueRow(title: "Gyroscope", value: stats(.gyroscope))
            }
        }
        .navigationTitle(recording.label.title)
        .toolbar {
            ShareLink(item: CSVExport(recordings: [recording]), preview: SharePreview("XRC motion recording"))
        }
    }

    private func stats(_ sensor: MotionRecording.Sensor) -> String {
        let rate = recording.rate(sensor).map { String(format: "%.1f/s", $0) } ?? "—"
        let gap = recording.largestGap(sensor).map { String(format: "max gap %.0f ms", $0 * 1000) } ?? ""
        return "\(recording.count(sensor)) · \(rate) · \(gap)"
    }

    private func axesChart(_ samples: [MotionRecording.Sample], unit: String) -> some View {
        Chart {
            ForEach(Array(samples.enumerated()), id: \.offset) { _, sample in
                LineMark(x: .value("Time", sample.time), y: .value(unit, sample.x), series: .value("Axis", "X"))
                    .foregroundStyle(by: .value("Axis", "X"))
                LineMark(x: .value("Time", sample.time), y: .value(unit, sample.y), series: .value("Axis", "Y"))
                    .foregroundStyle(by: .value("Axis", "Y"))
                LineMark(x: .value("Time", sample.time), y: .value(unit, sample.z), series: .value("Axis", "Z"))
                    .foregroundStyle(by: .value("Axis", "Z"))
            }
        }
        .chartForegroundStyleScale(["X": Color.red, "Y": Color.green, "Z": Color.blue])
        .chartYAxisLabel(unit)
        .frame(height: 170)
    }
}

/// The vertical rotation speed of several recordings, overlaid, each from its first reading.
struct RecordingComparisonScreen: View {
    let recordings: [MotionRecording]
    let settings: RotationGestureDetector.Settings

    var body: some View {
        List {
            Section {
                Chart {
                    ForEach(Array(recordings.enumerated()), id: \.element.id) { index, recording in
                        let name = "\(index + 1). \(recording.label.title)"
                        ForEach(Array(RotationGestureDetector.verticalRates(recording.samples, settings: settings).enumerated()),
                                id: \.offset) { _, point in
                            LineMark(x: .value("Time", point.time), y: .value("°/s", -point.rate),
                                     series: .value("Recording", name))
                                .foregroundStyle(by: .value("Recording", name))
                        }
                    }
                }
                .chartYAxisLabel("°/s, clockwise positive")
                .frame(height: 260)
            } footer: {
                Text("Vertical rotation speed: the gyroscope projected on the up direction, bias removed.")
            }
            Section("Recordings") {
                ForEach(Array(recordings.enumerated()), id: \.element.id) { index, recording in
                    let events = RotationGestureDetector.replay(recording.samples, settings: settings)
                        .compactMap { if case .recognized(let e) = $0 { e } else { nil } }
                    VStack(alignment: .leading) {
                        Text("\(index + 1). \(recording.label.title)")
                        Text(events.isEmpty ? "No event" : events.map(\.summary).joined(separator: "\n"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Comparison")
    }
}

/// The recordings as a CSV file, written when shared.
struct CSVExport: Transferable {
    let recordings: [MotionRecording]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { export in
            let url = URL.temporaryDirectory.appending(path: "XRC-motion-recordings.csv")
            try MotionRecording.csv(export.recordings).write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
#endif
