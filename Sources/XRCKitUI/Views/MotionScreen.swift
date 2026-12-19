#if os(iOS)
import Charts
import SwiftUI
import XRCKit

/// The remote's accelerometer and gyroscope, its orientation in 3D, and turn recognition.
struct MotionScreen: View {
    @Bindable var monitor: MotionMonitor
    /// For the log.
    let model: XRCDashboardModel

    private var remote: XRCRemote { monitor.remote }

    var body: some View {
        @Bindable var lab = monitor.rotationLab
        NavigationStack {
            List {
                sensorsSection
                orientationSection
                turnsSection
                rotationLabSection
                chartSection(title: "Accelerometer", unit: "g", sensor: .accelerometer,
                             latest: \.acceleration, isOn: monitor.isAccelerometerOn,
                             footer: "Includes gravity: about 1 g upward at rest. Raw values, unfiltered.")
                chartSection(title: "Gyroscope", unit: "°/s", sensor: .gyroscope,
                             latest: \.rotationRate, isOn: monitor.isGyroscopeOn,
                             footer: "Rotation speed around each axis, positive counterclockwise. A turn flat on a table shows on Z.")
                axesSection
            }
            .navigationTitle("Motion")
            .logButton(model: model)
            // The lab runs while its page is pushed: navigation state, not the page's appearance, which a tab
            // switch would also end.
            .navigationDestination(isPresented: $lab.isShown) {
                RotationLabScreen(lab: lab)
            }
        }
    }

    // MARK: Rotation Lab

    private var rotationLabSection: some View {
        Section {
            Button {
                monitor.rotationLab.isShown = true
            } label: {
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            // Colors, not hierarchical styles: a button's label is drawn in its tint.
                            Text("Rotation Lab")
                                .foregroundStyle(Color.primary)
                            Text("Measure rotation angles and explore turn detection.")
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                        }
                    } icon: {
                        Image(systemName: "dial.medium")
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .accessibilityHidden(true)
                }
            }
            .accessibilityHint("Opens Rotation Lab.")
        }
    }

    // MARK: Sensors

    private var sensorsSection: some View {
        Section {
            sensorToggle("Accelerometer", isOn: $monitor.isAccelerometerOn, state: monitor.accelerometerState,
                         rate: \.accelerometerRate, feature: .accelerometer)
            sensorToggle("Gyroscope", isOn: $monitor.isGyroscopeOn, state: monitor.gyroscopeState,
                         rate: \.gyroscopeRate, feature: .gyroscope)
        } header: {
            Text("Sensors")
        } footer: {
            if let operation = monitor.exclusiveOperation {
                Label(operation, systemImage: "lock.fill").foregroundStyle(.orange)
            } else {
                Text("Sensors run only while switched on. Turn them off to save Bluetooth traffic.")
            }
        }
    }

    private func sensorToggle(_ title: String, isOn: Binding<Bool>, state: XRCSensorState,
                              rate: KeyPath<MotionMonitor.Display, String?>, feature: XRCFeature) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            // During an exclusive operation a sensor can be turned off, not on.
            Toggle(title, isOn: isOn)
                .disabled(monitor.exclusiveOperation != nil && !isOn.wrappedValue)
            HStack(spacing: 12) {
                Label(state.title, systemImage: state.symbol)
                    .foregroundStyle(state.tint)
                Spacer(minLength: 0)
                ReadingRate(display: monitor.display, rate: rate)
            }
            .font(.footnote)
            if isUnavailable(feature) {
                Text("Not available on this remote.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Only a connected remote tells which sensors it has.
    private func isUnavailable(_ feature: XRCFeature) -> Bool {
        guard let device = remote.device else { return false }
        return !device.capabilities.supports(feature)
    }

    // MARK: Turns

    private var turnsSection: some View {
        Section {
            // During an exclusive operation turns can be turned off, not on, and running settings stay.
            Toggle("Recognize Turns", isOn: $monitor.isTurnsOn)
                .disabled(monitor.exclusiveOperation != nil && !monitor.isTurnsOn)
            Picker("Sensitivity", selection: $monitor.turnProfile) {
                ForEach(MotionMonitor.TurnProfile.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(monitor.exclusiveOperation != nil && monitor.isTurnsOn)
            if monitor.isTurnsOn, monitor.turns.isEmpty {
                Text("Turn the remote a quarter or half turn while flat, then pause.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(monitor.turns.enumerated()), id: \.offset) { index, turn in
                HStack {
                    Image(systemName: turn.direction == .clockwise ? "arrow.clockwise" : "arrow.counterclockwise")
                        .foregroundStyle(index == 0 ? Color.accentColor : .secondary)
                    Text(turnTitle(turn))
                    Spacer()
                    Text(String(format: "%.0f°", turn.angle))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Turns (Experimental)")
        } footer: {
            if let operation = monitor.exclusiveOperation {
                Label(operation, systemImage: "lock.fill").foregroundStyle(.orange)
            }
            Text("Detects quarter and half turns made flat, just after the remote stops. Standard suits most uses. Strict needs flatter, larger turns and ignores more handling. Sensitive also detects small turns, from 20°.")
        }
    }

    private func turnTitle(_ turn: XRCTurn) -> String {
        let size = switch turn.size {
        case .quarter: "Quarter turn"
        case .half: "Half turn"
        case .other: "Turn"
        }
        return "\(size) \(turn.direction)"
    }

    // MARK: Orientation

    private var orientationSection: some View {
        Section {
            if monitor.display.figure != nil {
                FigureRow(monitor: monitor)
                    .listRowBackground(Color.clear)
                if monitor.display.hasOrientation || monitor.display.status != nil {
                    OrientationBadges(display: monitor.display)
                        .listRowBackground(Color.clear)
                }
                if monitor.display.hasOrientation {
                    DisplayValueRow(title: "Pitch", display: monitor.display, value: \.pitch)
                    DisplayValueRow(title: "Roll", display: monitor.display, value: \.roll)
                }
                DisplayValueRow(title: "Turned", display: monitor.display, value: \.turned)
                DisplayValueRow(title: "Turn speed", display: monitor.display, value: \.turnSpeed)
                Button("Reset Orientation", systemImage: "scope") { monitor.resetOrientation() }
            } else if monitor.display.status == .initializing {
                SensorStatusBadge(.initializing)
                    .listRowBackground(Color.clear)
            } else if case .noData(let sensor) = monitor.display.status {
                NoDataNote(sensor: sensor)
            } else {
                Text(orientationPlaceholder)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Orientation")
        } footer: {
            Text(orientationFooter)
        }
    }

    /// Without the figure and with nothing under way: what the accelerometer waits for.
    private var orientationPlaceholder: String {
        guard monitor.isAccelerometerOn else { return "Turn on the accelerometer to see the remote's orientation." }
        if let operation = monitor.exclusiveOperation, !monitor.isAccelerometerRunning { return operation }
        return switch monitor.accelerometerState {
        case .waiting: "Waiting for the remote."
        case .unsupported: "This remote has no accelerometer."
        case .failed: "The accelerometer couldn't start."
        default: "Waiting for readings."
        }
    }

    private var orientationFooter: String {
        let figure = monitor.display.figure
        if figure?.followsTurns != true {
            return monitor.isGyroscopeOn && monitor.isAccelerometerOn
                ? "Tilt comes from gravity." : "Tilt comes from gravity. Turn on the gyroscope to follow turns."
        }
        if figure?.isCalibrated != true {
            return "Hold the remote still for a second to calibrate. Turns are relative: the remote has no compass."
        }
        return "Turns are relative: the remote has no compass. Positive turns are counterclockwise, seen from above."
    }

    // MARK: Charts

    private func chartSection(title: String, unit: String, sensor: MotionChartHistory.Sensor,
                              latest: KeyPath<MotionMonitor.Display, MotionMonitor.Readout.Axes?>, isOn: Bool,
                              footer: String) -> some View {
        Section {
            if isOn {
                MotionChart(history: monitor.chartHistory, sensor: sensor, unit: unit)
                    .frame(height: 170)
                AxisValues(display: monitor.display, axes: latest)
            } else {
                Text("Off").foregroundStyle(.secondary)
            }
        } header: {
            Text(title)
        } footer: {
            Text(footer)
        }
    }

    private var axesSection: some View {
        Section("Axes") {
            Text("With the screen toward you and the top up, **X** points right, **Y** up and **Z** out of the screen. Lying screen up, Z reads about +1 g.")
                .font(.footnote)
            Text("About 20 readings per second, at irregular intervals. Times are when this device receives them.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

// The views below read the display texts they show themselves: a new text updates only them, never the list.

/// The remote in 3D. Reads the attitude itself: its publications (up to 20 per second while the remote moves)
/// update this row only.
private struct FigureRow: View {
    let monitor: MotionMonitor

    var body: some View {
        // The row goes with the attitude (`display.figure`): `reference` is never drawn.
        RemoteFigure(attitude: monitor.attitude ?? .reference)
            .frame(height: 220)
            .frame(maxWidth: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Remote orientation")
            .accessibilityValue(monitor.display.figureDescription)
    }
}

/// The latest value of each axis.
private struct AxisValues: View {
    let display: MotionMonitor.Display
    let axes: KeyPath<MotionMonitor.Display, MotionMonitor.Readout.Axes?>

    var body: some View {
        let axes = display[keyPath: axes]
        HStack {
            value("X", axes?.x, .red)
            value("Y", axes?.y, .green)
            value("Z", axes?.z, .blue)
        }
        .font(.callout.monospacedDigit())
    }

    private func value(_ name: String, _ text: String?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(tint)
            Text(text ?? "—")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A sensor's readings per second.
private struct ReadingRate: View {
    let display: MotionMonitor.Display
    let rate: KeyPath<MotionMonitor.Display, String?>

    var body: some View {
        Text(display[keyPath: rate] ?? "—")
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }
}

/// The position, and Still or Moving; Initializing… or Calibrating… instead while the figure gets ready, with
/// "Keep the remote still." when calibrating lasts.
private struct OrientationBadges: View {
    let display: MotionMonitor.Display

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Side by side when both fit on one line each, else stacked (large text sizes).
            ViewThatFits(in: .horizontal) {
                HStack {
                    positionBadge
                    Spacer(minLength: 8)
                    statusBadge
                }
                .lineLimit(1)
                VStack(alignment: .leading, spacing: 8) {
                    positionBadge
                    statusBadge
                }
            }
            .labelStyle(BadgeLabelStyle())
            if display.status == .calibrating(needsStillness: true) {
                Label("Keep the remote still.", systemImage: "hand.raised")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if case .noData(let sensor) = display.status {
                NoDataNote(sensor: sensor)
            }
        }
    }

    @ViewBuilder private var statusBadge: some View {
        if case .noData = display.status {
            StatusBadge(title: "No Data", symbol: "exclamationmark.triangle.fill", tint: .orange)
        } else {
            SensorStatusBadge(status)
        }
    }

    @ViewBuilder private var positionBadge: some View {
        if display.hasOrientation {
            let position = display.position
            StatusBadge(title: position.title, symbol: position.symbol,
                        tint: position == .undetermined ? .secondary : .accentColor)
        }
    }

    private var status: SensorStatusBadge.Status {
        switch display.status {
        case .initializing, .noData: .initializing
        case .calibrating: .calibrating
        case nil: display.isStill ? .still : .moving
        }
    }
}

/// XRCKit reports the sensor on, but its readings don't come: says so, and how to ask the remote again. Goes at
/// the first reading.
private struct NoDataNote: View {
    let sensor: MotionChartHistory.Sensor

    var body: some View {
        let name = sensor == .accelerometer ? "accelerometer" : "gyroscope"
        VStack(alignment: .leading, spacing: 4) {
            Label("No \(name) data received.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("The remote accepted the request but sends no readings. Turn the \(name) off and on to ask again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A ``ValueRow`` whose value is a display text.
private struct DisplayValueRow: View {
    let title: String
    let display: MotionMonitor.Display
    let value: KeyPath<MotionMonitor.Display, String>

    var body: some View {
        ValueRow(title: title, value: display[keyPath: value])
    }
}

extension XRCOrientation.Position {
    var title: String {
        switch self {
        case .faceUp: "Face up"
        case .faceDown: "Face down"
        case .upright: "Upright"
        case .upsideDown: "Upside down"
        case .leftSideUp: "Left side up"
        case .rightSideUp: "Right side up"
        case .undetermined: "Undetermined"
        @unknown default: description.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .faceUp: "arrow.up.circle"
        case .faceDown: "arrow.down.circle"
        case .upright: "arrow.up.to.line"
        case .upsideDown: "arrow.down.to.line"
        case .leftSideUp: "arrow.left.circle"
        case .rightSideUp: "arrow.right.circle"
        default: "questionmark.circle"
        }
    }
}

extension XRCSensorState {
    var title: String {
        switch self {
        case .off: "Off"
        case .waiting: "Waiting for the remote"
        case .starting: "Starting"
        case .on: "On"
        case .unsupported: "Not on this remote"
        case .failed: "Failed"
        @unknown default: description.capitalized
        }
    }

    var symbol: String {
        switch self {
        case .on: "checkmark.circle.fill"
        case .starting, .waiting: "hourglass"
        case .unsupported: "nosign"
        case .failed: "exclamationmark.triangle.fill"
        default: "circle"
        }
    }

    var tint: Color {
        switch self {
        case .on: .green
        case .starting, .waiting: .orange
        case .failed: .red
        default: .secondary
        }
    }
}

#Preview {
    let model = XRCDashboardModel()
    return MotionScreen(monitor: model.motion, model: model)
}
#endif
