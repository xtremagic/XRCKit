import Charts
import SwiftUI
import XRCKit

/// The remote's accelerometer and gyroscope, the tilt XRCKit computes from them, and what they can't tell.
struct MotionScreen: View {
    @Bindable var monitor: MotionMonitor
    /// For the log.
    let model: DemoModel

    private var remote: XRCRemote { monitor.remote }

    var body: some View {
        NavigationStack {
            List {
                if monitor.isSimulated {
                    Section {
                        Label("Simulated readings made up by XRCDemo, not from a remote.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                sensorsSection
                orientationSection
                chartSection(title: "Accelerometer", unit: "g", format: "%+.3f", points: monitor.accelerations,
                             latest: monitor.acceleration, isOn: monitor.isAccelerometerOn,
                             footer: "Includes gravity: at rest, about 1 g pointing away from the ground. Values as the remote sends them, without filtering or calibration.")
                chartSection(title: "Gyroscope", unit: "°/s", format: "%+.1f", points: monitor.rotationRates,
                             latest: monitor.rotationRate, isOn: monitor.isGyroscopeOn,
                             footer: "Positive for a counterclockwise rotation seen from the end of the axis. Not integrated: without a reference, a heading computed from it would drift.")
                axesSection
            }
            .navigationTitle("Motion")
            .logButton(model: model)
        }
    }

    // MARK: Sensors

    private var sensorsSection: some View {
        Section {
            sensorToggle("Accelerometer", isOn: $monitor.isAccelerometerOn, state: monitor.accelerometerState,
                         rate: monitor.accelerometerRate, feature: .accelerometer)
            sensorToggle("Gyroscope", isOn: $monitor.isGyroscopeOn, state: monitor.gyroscopeState,
                         rate: monitor.gyroscopeRate, feature: .gyroscope)
        } header: {
            Text("Sensors")
        } footer: {
            Text("A sensor is on only while a switch asks for it; XRCKit turns it off when the last stream ends. The remote's chip keeps measuring for taps: switching off saves Bluetooth traffic and the remote's processing, not the chip.")
        }
    }

    private func sensorToggle(_ title: String, isOn: Binding<Bool>, state: XRCSensorState, rate: Double?,
                              feature: XRCFeature) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: isOn)
            HStack(spacing: 12) {
                Label(state.title, systemImage: state.symbol)
                    .foregroundStyle(state.tint)
                Spacer(minLength: 0)
                Text(rate.map { String(format: "%.1f readings/s", $0) } ?? "—")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.footnote)
            Text(capabilityText(feature))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .contain)
    }

    private func capabilityText(_ feature: XRCFeature) -> String {
        guard let device = remote.device else { return "Capability known after the first connection." }
        return device.capabilities.supports(feature) ? "This remote has it." : "This remote doesn't have it."
    }

    // MARK: Orientation

    private var orientationSection: some View {
        Section {
            if let orientation = monitor.orientation {
                TiltView(orientation: orientation)
                    .frame(height: 220)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                HStack {
                    StatusBadge(title: orientation.position.title, symbol: orientation.position.symbol,
                                tint: orientation.position == .undetermined ? .secondary : .accentColor)
                    Spacer()
                    StatusBadge(title: orientation.isStill ? "Still" : "Moving",
                                symbol: orientation.isStill ? "pause.circle" : "waveform.path",
                                tint: orientation.isStill ? .green : .orange)
                }
                .listRowBackground(Color.clear)
                ValueRow(title: "Pitch", value: String(format: "%+.0f°", orientation.pitch))
                ValueRow(title: "Roll", value: orientation.roll.map { String(format: "%+.0f°", $0) } ?? "Undefined near vertical")
            } else {
                Text(monitor.isAccelerometerOn ? "Waiting for readings." : "Turn on the accelerometer to see the tilt.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Orientation")
        } footer: {
            Text("Tilt only, computed by XRCKit from gravity. The remote has no compass: turning it flat on a table changes nothing, and the drawing never shows a heading. Positions are entered within 30°, kept up to 40°, after 200 ms: provisional settings.")
        }
    }

    // MARK: Charts

    private func chartSection(title: String, unit: String, format: String, points: [MotionMonitor.Point],
                              latest: XRCMotionVector?, isOn: Bool, footer: String) -> some View {
        Section {
            if isOn {
                MotionChart(points: points, unit: unit, start: monitor.windowStart)
                    .frame(height: 170)
                AxisValues(vector: latest, unit: unit, format: format)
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
            Text("Like an iPhone's: with the remote's face toward you and its top up, **X** points right, **Y** to the top, **Z** out of the face. Measured on the prototype; to be confirmed on production remotes.")
                .font(.footnote)
            Text("Readings arrive about 20 times per second with firmware 2.1, irregularly: the remote reads its sensors between other tasks, and Bluetooth adds delay. Times are reception times on this iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// X, Y and Z over the last seconds.
private struct MotionChart: View {
    let points: [MotionMonitor.Point]
    let unit: String
    let start: Double

    var body: some View {
        Chart {
            ForEach(Axis.allCases, id: \.self) { axis in
                ForEach(points.filter { $0.time >= start }) { point in
                    LineMark(x: .value("Time", point.time - start), y: .value(unit, axis.value(of: point.value)),
                             series: .value("Axis", axis.name))
                        .foregroundStyle(by: .value("Axis", axis.name))
                        .interpolationMethod(.linear)
                }
            }
        }
        .chartForegroundStyleScale(["X": Color.red, "Y": Color.green, "Z": Color.blue])
        .chartXScale(domain: 0...MotionMonitor.window)
        .chartXAxis {
            AxisMarks(values: .stride(by: 2)) { value in
                AxisGridLine()
                AxisValueLabel { if let seconds = value.as(Double.self) { Text("\(Int(seconds)) s") } }
            }
        }
        .chartYAxisLabel(unit)
        .chartPlotStyle { $0.clipped() }
        .chartLegend(position: .top, alignment: .leading)
        .accessibilityLabel("Chart of X, Y and Z over the last \(Int(MotionMonitor.window)) seconds")
    }

    enum Axis: CaseIterable {
        case x, y, z
        var name: String { self == .x ? "X" : self == .y ? "Y" : "Z" }
        func value(of vector: XRCMotionVector) -> Double { self == .x ? vector.x : self == .y ? vector.y : vector.z }
    }
}

/// The latest value of each axis.
private struct AxisValues: View {
    let vector: XRCMotionVector?
    let unit: String
    let format: String

    var body: some View {
        HStack {
            value("X", vector?.x, .red)
            value("Y", vector?.y, .green)
            value("Z", vector?.z, .blue)
        }
        .font(.callout.monospacedDigit())
    }

    private func value(_ name: String, _ number: Double?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(tint)
            Text(number.map { String(format: format, $0) + " " + unit } ?? "—")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The remote drawn as seen from above, tilted like the real one. The drawing turns it the shortest way
/// from lying face up: it shows the tilt, never a heading.
private struct TiltView: View {
    let orientation: XRCOrientation

    var body: some View {
        let up = orientation.up
        // The rotation that brings the remote's up direction toward the viewer: axis up × z, in the
        // remote's axes, converted to the view's, whose y points down; the angle is negated with it.
        let angle = acos(min(max(up.z, -1), 1))
        let axis: (x: CGFloat, y: CGFloat, z: CGFloat) = (up.y, up.x, 0)
        let showsBack = up.z < 0
        ZStack {
            Circle()
                .strokeBorder(.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: 200, height: 200)
            RemoteShape(showsBack: showsBack)
                .frame(width: 80, height: 150)
                .rotation3DEffect(.radians(-angle), axis: axis, perspective: 0.6)
                .animation(.easeOut(duration: 0.1), value: orientation.up)
        }
        .accessibilityElement()
        .accessibilityLabel("Tilt of the remote")
        .accessibilityValue("\(orientation.position.title), pitch \(Int(orientation.pitch)) degrees")
    }
}

/// A sketch of the remote: its screen near the top and its button below, or its plain back.
private struct RemoteShape: View {
    let showsBack: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 22)
            .fill(showsBack ? Color.gray.gradient : Color.black.gradient)
            // An outline keeps the black body visible on a dark background.
            .overlay {
                RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.35), lineWidth: 1)
            }
            .overlay {
                if showsBack {
                    Text("BACK").font(.caption.weight(.bold)).foregroundStyle(.white.opacity(0.8))
                } else {
                    VStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.teal.opacity(0.6))
                            .frame(width: 54, height: 28)
                        Circle()
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 30, height: 30)
                        Spacer()
                    }
                    .padding(.top, 16)
                }
            }
            .overlay(alignment: .top) {
                Capsule().fill(Color.orange).frame(width: 24, height: 4).padding(.top, 5)
            }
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
    let model = DemoModel()
    return MotionScreen(monitor: model.motion, model: model)
}
