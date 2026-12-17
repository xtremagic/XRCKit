#if DEBUG
import SwiftUI

/// EXPERIMENTAL, Debug only. The guided calibration's dial, seen from above: 0° at the top (the remote's
/// position when the measurement was set up), the target and its zone, the requested direction, the path
/// turned and the path left, and the remote turning live. Angles positive clockwise.
struct CalibrationDial: View {
    /// Requested angle, positive clockwise.
    let target: Double
    let tolerance: Double
    /// The remote's angle; nil while 0° isn't set yet or while it's hidden.
    let angle: Double?
    let zone: TargetGuide.Zone?

    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            let scale = size / 380
            ZStack {
                Canvas { context, canvasSize in
                    draw(in: &context, size: canvasSize)
                }
                RemoteTopView(style: .outline)
                    .scaleEffect(1.15 * scale)
                RemoteTopView(style: .ghost(.green))
                    .scaleEffect(1.15 * scale)
                    .rotationEffect(.degrees(target))
                if let angle {
                    RemoteTopView(style: .solid(Self.color(zone)))
                        .scaleEffect(1.15 * scale)
                        .rotationEffect(.degrees(angle))
                }
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(accessibilityText)
    }

    static func color(_ zone: TargetGuide.Zone?) -> Color {
        switch zone {
        case .reached: .green
        case .over: .orange
        case .wrongWay: .red
        case .toward, nil: .blue
        }
    }

    private var accessibilityText: String {
        let direction = target >= 0 ? "clockwise" : "counterclockwise"
        guard let angle else { return "Target \(Int(abs(target))) degrees \(direction)" }
        return "Target \(Int(abs(target))) degrees \(direction), turned \(Int((target >= 0 ? angle : -angle).rounded())) degrees"
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let radius = min(size.width, size.height) / 2 - 4
        let scale = radius / 186
        let track = radius - 60 * scale
        let sign: Double = target >= 0 ? 1 : -1

        // Graduations every 5°, longer every 15° and 30°; labels every 30°, as degrees either way from 0°.
        for degrees in stride(from: 0, to: 360, by: 5) {
            let long = degrees % 30 == 0, medium = degrees % 15 == 0
            let length = (long ? 16 : medium ? 10 : 6) * scale
            var tick = Path()
            tick.move(to: Self.point(Double(degrees), radius, center))
            tick.addLine(to: Self.point(Double(degrees), radius - length, center))
            context.stroke(tick, with: .color(degrees == 0 ? .primary : .secondary),
                           lineWidth: (degrees == 0 ? 4 : long ? 2.5 : medium ? 1.5 : 1) * scale)
            if long {
                let value = degrees <= 180 ? degrees : 360 - degrees
                let label = Text("\(value)°")
                    .font(.system(size: (degrees == 0 ? 20 : 15) * scale, weight: degrees == 0 ? .heavy : .semibold,
                                  design: .rounded))
                    .foregroundStyle(degrees == 0 ? Color.primary : Color.secondary)
                context.draw(label, at: Self.point(Double(degrees), radius - 32 * scale, center))
            }
        }

        // The track, the target zone and the target line.
        context.stroke(Path(ellipseIn: CGRect(x: center.x - track, y: center.y - track, width: track * 2, height: track * 2)),
                       with: .color(.secondary.opacity(0.15)), lineWidth: 14 * scale)
        context.stroke(Self.arc(target - tolerance, target + tolerance, track, center),
                       with: .color(.green.opacity(0.35)), style: StrokeStyle(lineWidth: 30 * scale, lineCap: .butt))
        var line = Path()
        line.move(to: Self.point(target, track - 22 * scale, center))
        line.addLine(to: Self.point(target, track + 22 * scale, center))
        context.stroke(line, with: .color(.green), style: StrokeStyle(lineWidth: 4 * scale, lineCap: .round))

        // The 0° axis.
        var axis = Path()
        axis.move(to: center)
        axis.addLine(to: Self.point(0, track - 16 * scale, center))
        context.stroke(axis, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1.5 * scale, dash: [4 * scale, 4 * scale]))

        // Path left, then path turned.
        let turned = angle ?? 0
        context.stroke(Self.arc(turned, target, track, center), with: .color(.secondary.opacity(0.55)),
                       style: StrokeStyle(lineWidth: 5 * scale, lineCap: .round, dash: [2 * scale, 9 * scale]))
        if let angle, abs(angle) > 0.5 {
            context.stroke(Self.arc(0, angle, track, center), with: .color(Self.color(zone)),
                           style: StrokeStyle(lineWidth: 14 * scale, lineCap: .round))
        }

        // The requested direction: an arrowhead on the track just after 0°.
        let tip = 14 * sign
        let base = 2 * sign
        var arrow = Path()
        arrow.move(to: Self.point(tip, track, center))
        arrow.addLine(to: Self.point(base, track - 11 * scale, center))
        arrow.addLine(to: Self.point(base, track + 11 * scale, center))
        arrow.closeSubpath()
        context.fill(arrow, with: .color(.primary))
    }

    /// The point at `degrees` clockwise from the top.
    static func point(_ degrees: Double, _ radius: Double, _ center: CGPoint) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + radius * sin(radians), y: center.y - radius * cos(radians))
    }

    static func arc(_ from: Double, _ to: Double, _ radius: Double, _ center: CGPoint) -> Path {
        var path = Path()
        let steps = max(2, Int(abs(to - from).rounded(.up)))
        for index in 0...steps {
            let degrees = from + (to - from) * Double(index) / Double(steps)
            let point = point(degrees, radius, center)
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

/// Target, current and remaining angles, in the requested direction, readable from a distance.
struct DialReadout: View {
    let target: Double
    /// nil while hidden or not set.
    let angle: Double?
    let zone: TargetGuide.Zone?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            column("Target", "\(Int(abs(target)))°", .primary)
            column("Current", angle.map { "\(Int(progress($0).rounded()))°" } ?? "—", CalibrationDial.color(zone))
            column(remainingTitle, remainingValue, remainingColor)
        }
        .accessibilityElement(children: .combine)
    }

    private func progress(_ angle: Double) -> Double {
        target >= 0 ? angle : -angle
    }

    private var remainingTitle: String {
        if zone == .wrongWay { return "Wrong Way" }
        guard let angle else { return "Remaining" }
        // Past the target, within the tolerance or not.
        return abs(target) - progress(angle) < -0.5 ? "Over" : "Remaining"
    }

    private var remainingValue: String {
        guard let angle else { return "—" }
        let left = abs(target) - progress(angle)
        return "\(Int(abs(left).rounded()))°"
    }

    private var remainingColor: Color {
        switch zone {
        case .over: .orange
        case .wrongWay: .red
        case .reached: .green
        default: .primary
        }
    }

    private func column(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .font(.system(size: 50, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity)
    }
}

/// The remote seen from above, screen up: its top is at the top.
struct RemoteTopView: View {
    enum Style: Equatable {
        /// The remote itself.
        case plain
        /// The remote, outlined in a color.
        case solid(Color)
        /// Where it should end: a dashed outline.
        case ghost(Color)
        /// Where it started: a faint outline.
        case outline
    }

    var style: Style = .plain

    var body: some View {
        RoundedRectangle(cornerRadius: 18)
            .fill(fill)
            .strokeBorder(stroke, style: StrokeStyle(lineWidth: lineWidth, dash: dashed ? [6, 5] : []))
            .frame(width: 64, height: 128)
            .overlay(alignment: .top) {
                if showsDetails {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(.black.opacity(0.8))
                        .frame(width: 44, height: 26)
                        .padding(.top, 14)
                }
            }
            .overlay(alignment: .bottom) {
                if showsDetails {
                    Circle().strokeBorder(.secondary, lineWidth: 2).frame(width: 22, height: 22).padding(.bottom, 18)
                }
            }
    }

    private var showsDetails: Bool {
        switch style {
        case .plain, .solid: true
        case .ghost, .outline: false
        }
    }

    private var dashed: Bool {
        if case .ghost = style { true } else { false }
    }

    private var lineWidth: Double {
        switch style {
        case .solid: 4
        case .ghost: 3
        default: 2
        }
    }

    private var fill: Color {
        switch style {
        case .plain: .gray.opacity(0.25)
        case .solid: Color(white: 0.85)
        case .ghost(let color): color.opacity(0.12)
        case .outline: .clear
        }
    }

    private var stroke: Color {
        switch style {
        case .plain: .secondary
        case .solid(let color): color
        case .ghost(let color): color
        case .outline: .secondary.opacity(0.45)
        }
    }
}
#endif
