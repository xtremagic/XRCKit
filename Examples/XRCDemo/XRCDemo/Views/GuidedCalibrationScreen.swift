#if DEBUG
import SwiftUI
import XRCKit

/// EXPERIMENTAL, Debug builds only. The guided rotation calibration: the app leads every measurement with
/// beeps and a countdown, so that the iPhone stays on the table while the hands move the remote.
struct GuidedCalibrationScreen: View {
    let session: CalibrationSession
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch session.phase {
            case .overview:
                CalibrationOverview(session: session)
            case .seriesSummary(let number):
                SeriesSummaryView(session: session, series: number)
            case .finished:
                CampaignFinishedView(session: session)
            default:
                CalibrationRunView(session: session)
            }
        }
        .navigationTitle("Guided Calibration")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(session.isActive && session.phase != .finished)
        .toolbar(session.isActive ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if session.phase == .paused || session.phase == .finished || isSummary {
                Button("Leave") { session.leave() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { session.pause() }
        }
        .onDisappear { session.leave() }
    }

    private var isSummary: Bool {
        if case .seriesSummary = session.phase { true } else { false }
    }
}

// MARK: - Overview

private struct CalibrationOverview: View {
    let session: CalibrationSession

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("53 measurements in 9 series, about 25 minutes.")
                        .font(.headline)
                    Text("The iPhone leads each measurement: once the remote is still its position becomes 0°, then a countdown, a beep to start the gesture, a double beep to stop. No need to put the remote back exactly between measurements. Every measurement is saved at once, whatever the detector decides, and the Mac fetches each series when it ends.")
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section {
                Picker("Mode", selection: Bindable(session).mode) {
                    ForEach(CalibrationMode.allCases) { Text($0.title).tag($0) }
                }
                Stepper(value: Bindable(session).guidanceSettings.tolerance,
                        in: CalibrationGuidanceSettings.toleranceRange, step: 1) {
                    LabeledContent("Target tolerance", value: "±\(Int(session.guidanceSettings.tolerance))°")
                }
            } header: {
                Text("Guidance")
            } footer: {
                Text(session.mode == .guided
                     ? "Guided: a live dial shows the angle turned and the target; a chime plays on reaching it. For calibrating the recognition of gestures: these angles come from the gyroscope itself, so they say nothing about its accuracy."
                     : "Independent Validation: the dial shows the target only; the angle measured appears after the gesture. Turn against the printed protractor, the independent reference, to check the gyroscope's angles.")
            }

            Section("Before You Start") {
                Label("Remote on a table, screen up, connected.", systemImage: "rectangle.portrait")
                Label("iPhone propped where you can see it; sound up: the beeps play even in silent mode.",
                      systemImage: "speaker.wave.2")
                Label("Don't touch the iPhone between gestures: it moves on by itself and stays awake.",
                      systemImage: "hand.raised.slash")
                Label("The remote won't vibrate: the app sends it nothing during the campaign.",
                      systemImage: "iphone.radiowaves.left.and.right")
            }

            Section {
                ForEach(CalibrationPlan.series, id: \.number) { series in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(series.number). \(series.title)")
                            Text(series.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Text("\(series.steps.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Series")
            } footer: {
                Text("Rotation series ask for slow, natural and quick gestures; the angles are references made by hand, so approximate.")
            }

            Section {
                ForEach(session.unfinished, id: \.id) { campaign in
                    if let mode = campaign.mode {
                        Button {
                            session.resume(campaign)
                        } label: {
                            Label("Resume \(mode.title) Campaign: \(campaign.retainedCount) of \(CalibrationPlan.steps.count) done",
                                  systemImage: "play.circle")
                        }
                        .disabled(!isConnected)
                    } else {
                        Label("Earlier campaign without the dial: \(campaign.retainedCount) measurements kept on file, not resumable",
                              systemImage: "archivebox")
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    session.startNewCampaign()
                } label: {
                    Label("Start New \(session.mode.title) Campaign", systemImage: "record.circle")
                }
                .disabled(!isConnected)
            } footer: {
                Text(footer)
            }
        }
        .onAppear { session.refresh() }
    }

    private var isConnected: Bool { session.remote.connectionState == .connected }

    private var footer: String {
        let kind = session.kind == .physical
            ? "Measurements of the real remote, kept apart from the virtual remote's."
            : "Virtual remote: these measurements are kept apart and never mixed with a real remote's."
        return (isConnected ? "" : "Connect the remote first. ") + kind
    }
}

// MARK: - Measurement under way

private struct CalibrationRunView: View {
    let session: CalibrationSession

    var body: some View {
        VStack(spacing: 10) {
            progress
            if let step = session.step, let target = session.target {
                heading(step)
                CalibrationDial(target: target, tolerance: session.guidanceSettings.tolerance, angle: shownAngle,
                                zone: zone)
                    .layoutPriority(1)
                DialReadout(target: target, angle: shownAngle, zone: zone)
            } else if let step = session.step {
                GestureIllustration(step: step, isMoving: session.phase == .gesture || isPreview)
                    .frame(minHeight: 120, maxHeight: 210)
                instruction(step)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
            PhaseBanner(session: session, compact: session.target != nil)
            controls
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private var isPreview: Bool {
        switch session.phase {
        case .settling, .countdown, .waitingForReadings, .paused: true
        default: false
        }
    }

    /// The angle the dial shows: live in guided mode; in independent validation, only the angle at the stop
    /// signal, once the gesture is over.
    private var shownAngle: Double? {
        switch session.runningMode {
        case .guided:
            return session.dialAngle
        case .validation:
            switch session.phase {
            case .returning, .problem: return session.angleAtStop
            default: return nil
            }
        }
    }

    private var zone: TargetGuide.Zone? {
        guard let target = session.target, let shownAngle else { return nil }
        return TargetGuide(target: target, settings: session.guidanceSettings).zone(shownAngle)
    }

    private func heading(_ step: CalibrationPlan.Step) -> some View {
        HStack(spacing: 8) {
            if let direction = step.direction {
                Image(systemName: direction.symbol)
            }
            Text(step.title)
            if let speed = step.speed {
                Text("·").foregroundStyle(.secondary)
                Image(systemName: speed.symbol).foregroundStyle(.teal)
                Text(speed.title).foregroundStyle(.teal)
            }
        }
        .font(.title2.weight(.bold))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .combine)
    }

    private var progress: some View {
        let done = session.campaign?.retainedCount ?? 0
        let total = CalibrationPlan.steps.count
        let step = session.step
        let series = CalibrationPlan.series.first { $0.number == step?.series }
        let seriesDone = series.map { session.campaign?.retained(series: $0.number).count ?? 0 } ?? 0
        if session.target != nil, let series {
            return AnyView(ProgressView(value: Double(seriesDone), total: Double(series.steps.count)) {
                HStack {
                    Text("Series \(series.number) of \(CalibrationPlan.series.count)")
                    Spacer()
                    Text("\(seriesDone) of \(series.steps.count) · \(done) of \(total) in all").monospacedDigit()
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            .tint(.orange))
        }
        return AnyView(VStack(spacing: 10) {
            ProgressView(value: Double(done), total: Double(total)) {
                HStack {
                    Text("Campaign")
                    Spacer()
                    Text("\(done) of \(total)").monospacedDigit()
                }
                .font(.caption)
            }
            if let series {
                ProgressView(value: Double(seriesDone), total: Double(series.steps.count)) {
                    HStack {
                        Text("Series \(series.number) of \(CalibrationPlan.series.count): \(series.title)")
                        Spacer()
                        Text("\(seriesDone) of \(series.steps.count)").monospacedDigit()
                    }
                    .font(.caption)
                }
                .tint(.orange)
            }
        })
    }

    private func instruction(_ step: CalibrationPlan.Step) -> some View {
        VStack(spacing: 6) {
            Text(step.instruction)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text(step.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if let direction = step.direction {
                    StatusBadge(title: direction.title, symbol: direction.symbol,
                                tint: direction == .clockwise ? .orange : .blue)
                }
                if let angle = step.angle {
                    StatusBadge(title: "\(Int(angle))°", symbol: "angle", tint: .purple)
                }
                if let speed = step.speed {
                    StatusBadge(title: speed.title, symbol: speed.symbol, tint: .teal)
                }
            }
        }
    }

    /// Side by side when both titles fit, otherwise stacked: never a truncated title.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { buttons(short: false) }
            HStack(spacing: 12) { buttons(short: true) }
            VStack(spacing: 10) { buttons(short: false).frame(maxWidth: .infinity) }
        }
        .controlSize(.large)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
    }

    private func buttons(short: Bool) -> some View {
        Group {
            if session.phase == .paused {
                Button("Resume", systemImage: "play.fill") { session.resumeRunning() }
                    .buttonStyle(.borderedProminent)
            } else if case .problem = session.phase {
                Button("Keep and Continue", systemImage: "arrow.right") { session.keepAndContinue() }
                    .buttonStyle(.bordered)
            } else {
                Button("Pause", systemImage: "pause.fill") { session.pause() }
                    .buttonStyle(.bordered)
            }
            Button(short ? "Repeat Last" : "Repeat Last Measurement", systemImage: "arrow.counterclockwise") {
                session.repeatLast()
            }
            .buttonStyle(.bordered)
            .disabled(!session.canRepeatLast)
            .accessibilityLabel("Repeat Last Measurement")
        }
    }
}

/// What to do now, big enough to read from a distance, with the time left.
private struct PhaseBanner: View {
    let session: CalibrationSession
    /// Below the dial: smaller, no explanation while recording.
    var compact = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05)) { context in
            let fraction = session.phaseDuration > 0
                ? min(1, context.date.timeIntervalSince(session.phaseStart) / session.phaseDuration) : 0
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    if let symbol {
                        Image(systemName: symbol).font(.system(size: compact ? 28 : 34, weight: .bold))
                    }
                    Text(title)
                        .font(.system(size: isCountdown ? (compact ? 48 : 64) : (compact ? 30 : 34), weight: .heavy,
                                      design: .rounded))
                        .contentTransition(.numericText())
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                }
                .foregroundStyle(tint)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if session.phaseDuration > 0 {
                    ProgressView(value: fraction).tint(tint)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(compact ? 10 : 16)
            .background(tint.opacity(0.12), in: .rect(cornerRadius: 20))
        }
        .accessibilityElement(children: .combine)
    }

    private var isCountdown: Bool {
        if case .countdown = session.phase { true } else { false }
    }

    private var title: String {
        switch session.phase {
        case .waitingForReadings: "Waiting for the remote"
        case .settling: session.target != nil ? "Let go of the remote" : "Get ready"
        case .countdown(let second): "\(second)"
        case .holdBefore: "Hold still"
        case .gesture: session.step?.gesture == .still ? "Don't touch" : "Go!"
        case .holdAfter: "Stop. Hold still"
        case .returning: session.runningMode == .validation && session.target != nil ? "Measured" : "Saved"
        case .problem: "Check this measurement"
        case .paused: "Paused"
        default: ""
        }
    }

    private var symbol: String? {
        switch session.phase {
        case .waitingForReadings: "antenna.radiowaves.left.and.right"
        case .gesture: "figure.wave"
        case .holdBefore, .holdAfter: "hand.raised.fill"
        case .returning: "checkmark.circle.fill"
        case .problem: "exclamationmark.triangle.fill"
        case .paused: "pause.circle.fill"
        default: nil
        }
    }

    private var tint: Color {
        switch session.phase {
        case .gesture: .green
        case .holdBefore, .holdAfter: .orange
        case .returning: .blue
        case .problem: .red
        default: .primary
        }
    }

    private var subtitle: String? {
        switch session.phase {
        case .waitingForReadings: "The remote must be connected and sending readings."
        case .settling:
            session.target != nil ? "Screen up, anywhere on the table: 0° is set once it's still."
                : "Place the remote screen up, hands ready, iPhone untouched."
        case .countdown: compact ? nil : "Recording starts after the countdown: keep the remote still."
        case .holdBefore: compact ? nil : "Recording. Wait for the beep."
        case .gesture: compact ? nil : session.step.map { "\($0.instruction). Stop at the double beep." }
        case .holdAfter: compact ? nil : "Recording a few still readings."
        case .returning:
            if session.runningMode == .validation, let target = session.target, let angle = session.angleAtStop {
                "\(Int((target >= 0 ? angle : -angle).rounded()))° by the gyroscope, target \(Int(abs(target)))°. Compare with the protractor."
            } else if let measurement = session.lastMeasurement {
                "\(CalibrationVerdict(measurement).text)."
            } else { nil }
        case .problem(let problems): problems.joined(separator: "\n") + "\nRepeat it, or keep it and continue."
        case .paused: "Nothing is recorded. Resume when ready: the measurement starts over."
        default: nil
        }
    }
}

// MARK: - Illustration

/// The expected gesture, seen from above, looping.
private struct GestureIllustration: View {
    let step: CalibrationPlan.Step
    let isMoving: Bool

    var body: some View {
        TimelineView(.animation(paused: !isMoving)) { context in
            let progress = isMoving ? cycleProgress(context.date) : 0
            ZStack {
                if step.gesture == .rotation, let angle = step.angle {
                    let signed = step.direction == .clockwise ? angle : -angle
                    GuideArc(degrees: signed)
                        .stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 10, lineCap: .round, dash: [2, 14]))
                        .frame(width: 190, height: 190)
                    Image(systemName: step.direction?.symbol ?? "arrow.clockwise")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(tint)
                        .offset(x: 112, y: -84)
                    RemoteTopView()
                        .rotationEffect(.degrees(signed * progress))
                } else if step.gesture == .lateral {
                    let side: Double = step.side == "left" ? -1 : 1
                    Image(systemName: side < 0 ? "arrow.left" : "arrow.right")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(tint)
                        .offset(y: -90)
                    RemoteTopView()
                        .offset(x: side * 70 * progress)
                } else if step.gesture == .ordinary {
                    RemoteTopView()
                        .scaleEffect(1 + 0.15 * sin(.pi * progress))
                        .rotationEffect(.degrees(12 * sin(2 * .pi * progress)))
                        .offset(y: -18 * sin(.pi * progress))
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(tint)
                        .offset(x: 70, y: 50)
                } else {
                    RemoteTopView()
                    Image(systemName: "hand.raised.slash.fill")
                        .font(.system(size: 34))
                        .foregroundStyle(tint)
                        .offset(x: 75, y: 50)
                        .opacity(0.5 + 0.5 * sin(2 * .pi * progress))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement()
        .accessibilityLabel("Expected gesture: \(step.instruction). \(step.detail)")
    }

    private var tint: Color {
        step.direction == .counterclockwise ? .blue : step.direction == .clockwise ? .orange : .teal
    }

    /// 0 to 1 over the movement, held at 1, then back to 0: eased like a hand's turn.
    private func cycleProgress(_ date: Date) -> Double {
        let move = step.illustrationDuration
        let cycle = move + 1.2
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
        guard t < move else { return 1 }
        return (1 - cos(.pi * t / move)) / 2
    }
}

/// An arc from the top, `degrees` positive clockwise on screen.
private struct GuideArc: Shape {
    var degrees: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2,
                    startAngle: .degrees(-90), endAngle: .degrees(-90 + degrees), clockwise: degrees < 0)
        return path
    }
}

// MARK: - Results

/// How a measurement compares with what was asked, under the detector's current thresholds.
struct CalibrationVerdict {
    enum Outcome { case correct, missed, wrongDirection, double, falseTrigger, noEvent, problem }

    let outcome: Outcome
    let text: String

    init(_ measurement: CalibrationMeasurement) {
        let summary = measurement.computed.summary
        let events = measurement.computed.outputs.filter { $0.kind == .recognized }
        let step = measurement.step
        let angle = Int(abs(summary.angle).rounded())
        if !summary.usable {
            outcome = .problem
            text = "Problem: \(summary.problems.first ?? "unusable")"
        } else if step.gesture == .rotation, let expected = step.direction {
            let right = events.count { $0.direction == expected }
            if events.isEmpty {
                outcome = .missed
                text = "Not recognized (turned about \(angle)°)"
            } else if right == 0 {
                outcome = .wrongDirection
                text = "Wrong direction (turned about \(angle)°)"
            } else if events.count > 1 {
                outcome = .double
                text = "\(events.count) events for one turn"
            } else {
                outcome = .correct
                text = "Recognized, \(Int((events[0].angle ?? 0).rounded()))°"
            }
        } else if events.isEmpty {
            outcome = .noEvent
            text = "No event"
        } else {
            outcome = .falseTrigger
            text = "False trigger: \(events.count) event(s)"
        }
    }

    var isGood: Bool { outcome == .correct || outcome == .noEvent }
    var tint: Color { outcome == .problem ? .red : isGood ? .green : .orange }
}

private struct SeriesSummaryView: View {
    let session: CalibrationSession
    let series: Int
    @State private var measurements: [CalibrationMeasurement] = []

    var body: some View {
        List {
            Section {
                let verdicts = measurements.map(CalibrationVerdict.init)
                LabeledContent("Measurements", value: "\(measurements.count)")
                LabeledContent("As expected", value: "\(verdicts.count(where: \.isGood)) of \(measurements.count)")
                LabeledContent("Problems", value: "\(verdicts.count { $0.outcome == .problem })")
            } header: {
                Text("Series \(series) Complete: \(plan?.title ?? "")")
            } footer: {
                Text("Saved on this iPhone; the Mac fetches the series by itself. Under the detector's current thresholds, unchanged during the campaign. A 30° turn is below its minimum angle (45°): not recognized by design.")
            }
            Section("Measurements") {
                ForEach(measurements) { measurement in
                    let verdict = CalibrationVerdict(measurement)
                    let summary = measurement.computed.summary
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("\(measurement.step.index). \(measurement.step.title)")
                            if let speed = measurement.step.speed {
                                Text(speed.title).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: verdict.isGood ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(verdict.tint)
                        }
                        Text(verdict.text).font(.caption).foregroundStyle(verdict.tint)
                        Text(String(format: "Orientation change %+.0f°, peak %.0f °/s, %.0f readings/s",
                                    summary.angle, summary.peakRate, summary.gyroscopeRate ?? 0))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if let next = CalibrationPlan.series.first(where: { $0.number == series + 1 }) {
                    Button {
                        session.startNextSeries()
                    } label: {
                        Label("Start Series \(next.number): \(next.title)", systemImage: "play.fill")
                    }
                }
                Button("Repeat Last Measurement", systemImage: "arrow.counterclockwise") { session.repeatLast() }
                    .disabled(!session.canRepeatLast)
            }
        }
        .task(id: session.campaign?.updated) { measurements = session.measurements(series: series) }
    }

    private var plan: CalibrationPlan.Series? { CalibrationPlan.series.first { $0.number == series } }
}

private struct CampaignFinishedView: View {
    let session: CalibrationSession

    var body: some View {
        List {
            Section {
                Label("Campaign complete", systemImage: "checkmark.seal.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                LabeledContent("Measurements kept", value: "\(session.campaign?.retainedCount ?? 0)")
                LabeledContent("Attempts", value: "\(session.campaign?.entries.count ?? 0)")
            } footer: {
                Text("Everything is saved on this iPhone and stays there. The screen can sleep again.")
            }
            Section {
                Button("Repeat Last Measurement", systemImage: "arrow.counterclockwise") { session.repeatLast() }
                    .disabled(!session.canRepeatLast)
                Button("Done") { session.leave() }
            }
        }
    }
}

extension CalibrationPlan.Speed {
    var symbol: String {
        switch self {
        case .slow: "tortoise"
        case .natural: "figure.walk"
        case .fast: "hare"
        }
    }
}
#endif
