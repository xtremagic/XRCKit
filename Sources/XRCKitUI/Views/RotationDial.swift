#if os(iOS)
import SwiftUI
import XRCKit

/// The angle turned since the last reset, seen from above: 0° at the top, clockwise positive.
///
/// Only this view reads the lab's angle, so each reading redraws the dial alone. The needle follows the angle
/// without wrapping it, so it never spins back the long way; a new reference makes it jump instead.
struct RotationDial: View {
    let lab: RotationLabModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let angle = lab.angle
        let gesture = lab.current
        let isMeasuring = lab.isMeasuring
        ZStack {
            DialFace()
            ZStack {
                if isMeasuring, let gesture {
                    // The turn under way, from where it began to the needle.
                    GestureArc(start: angle - gesture.signedAngle, end: angle)
                        .stroke(gesture.direction.tint.opacity(0.35),
                                style: StrokeStyle(lineWidth: 14, lineCap: .round))
                        .padding(34)
                }
                Needle(tint: isMeasuring ? gesture?.direction.tint ?? .primary : .secondary)
                    .rotationEffect(.degrees(isMeasuring ? angle : 0))
            }
            // A new reference (Reset, or the lab starting again) jumps to the new angle.
            .id(lab.referenceEpoch)
            .transition(.identity)
            .animation(reduceMotion ? nil : .linear(duration: 0.06), value: angle)
            // Inside a drawing of fixed proportions: the text grows up to a point, VoiceOver reads the value.
            DialReadout(angle: isMeasuring ? angle : nil)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .padding(64)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("Angle since reset")
        .accessibilityValue(isMeasuring ? Self.spokenAngle(angle) : "Not measuring")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// The angle as VoiceOver reads it: "92 degrees clockwise".
    static func spokenAngle(_ angle: Double) -> String {
        let degrees = Int(abs(angle).rounded())
        guard degrees != 0 else { return "0 degrees" }
        return "\(degrees) degrees \(angle > 0 ? "clockwise" : "counterclockwise")"
    }
}

/// The angle and its direction, in the middle of the dial.
private struct DialReadout: View {
    /// nil while the lab isn't measuring.
    let angle: Double?

    var body: some View {
        VStack(spacing: 2) {
            Text(angle.map { "\(Int(abs($0).rounded()))°" } ?? "—")
                .font(.system(.largeTitle, design: .rounded).weight(.semibold).monospacedDigit())
            Text(direction)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.4)
    }

    private var direction: String {
        guard let angle else { return " " }
        let degrees = abs(angle).rounded()
        if degrees == 0 { return " " }
        return angle > 0 ? "Clockwise" : "Counterclockwise"
    }
}

/// The graduations, drawn once: they don't depend on the angle.
private struct DialFace: View {
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) / 2 - 2
            let scale = radius / 160
            context.stroke(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                  width: radius * 2, height: radius * 2)),
                           with: .color(.secondary.opacity(0.3)), lineWidth: 2 * scale)
            for degrees in stride(from: 0, to: 360, by: 15) {
                let major = degrees % 90 == 0
                var tick = Path()
                tick.move(to: point(Double(degrees), radius - 4 * scale, center))
                tick.addLine(to: point(Double(degrees), radius - (major ? 18 : 10) * scale, center))
                context.stroke(tick, with: .color(degrees == 0 ? .primary : .secondary.opacity(major ? 0.8 : 0.45)),
                               lineWidth: (degrees == 0 ? 3.5 : major ? 2 : 1) * scale)
            }
            for (degrees, title) in [(0, "0°"), (90, "+90°"), (180, "180°"), (270, "−90°")] {
                let label = Text(title)
                    .font(.system(size: 13 * scale, weight: degrees == 0 ? .bold : .medium, design: .rounded))
                    .foregroundStyle(degrees == 0 ? Color.primary : Color.secondary)
                context.draw(label, at: point(Double(degrees), radius - (degrees % 180 == 0 ? 34 : 44) * scale, center))
            }
        }
        .accessibilityHidden(true)
    }

    /// The point at `degrees` clockwise from the top.
    private func point(_ degrees: Double, _ radius: Double, _ center: CGPoint) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: center.x + radius * sin(radians), y: center.y - radius * cos(radians))
    }
}

/// The needle: an arrow from the center toward the angle, pointing up before rotation.
private struct Needle: View {
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let radius = min(geometry.size.width, geometry.size.height) / 2
            Path { path in
                let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
                // Inside the labels.
                let tip = CGPoint(x: center.x, y: center.y - radius * 0.6)
                let width = radius * 0.06
                path.move(to: tip)
                path.addLine(to: CGPoint(x: center.x - width, y: tip.y + width * 2.6))
                path.addLine(to: CGPoint(x: center.x + width, y: tip.y + width * 2.6))
                path.closeSubpath()
            }
            .fill(tint)
        }
        .accessibilityHidden(true)
    }
}

/// An arc between two angles on the dial, degrees clockwise from the top, at most one turn shown.
private struct GestureArc: Shape {
    var start: Double
    var end: Double

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(start, end) }
        set { (start, end) = (newValue.first, newValue.second) }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        let from = max(end - 359.9, min(end + 359.9, start))
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2,
                    startAngle: .degrees(-90 + from), endAngle: .degrees(-90 + end), clockwise: end < from)
        return path
    }
}

extension RotationLabModel.Gesture {
    /// The angle turned so far, clockwise positive.
    var signedAngle: Double { direction == .clockwise ? angle : -angle }
}

extension XRCTurn.Direction {
    /// Clockwise orange, counterclockwise blue, as on the dial and in the results.
    var tint: Color { self == .clockwise ? .orange : .blue }
    var symbol: String { self == .clockwise ? "arrow.clockwise" : "arrow.counterclockwise" }
    var title: String { self == .clockwise ? "Clockwise" : "Counterclockwise" }
}
#endif
