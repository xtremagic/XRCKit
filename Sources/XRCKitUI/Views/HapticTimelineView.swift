#if os(iOS)
import SwiftUI
import XRCKit

/// A pattern drawn over time: one block per step, its width the step's nominal length, its height the
/// nominal drive amplitude (effects: a fixed height, their amplitude varies within the effect). Pauses are a
/// thin grey bar on the baseline. Effects whose length isn't documented are drawn dashed, at a placeholder
/// width: the drawing never presents a length as known or measured when it isn't.
struct HapticTimelineView: View {
    let segments: [HapticTimelineSegment]
    var height: CGFloat = 40
    /// Milliseconds the full width stands for, to compare several timelines; the pattern's own length
    /// when `nil` or shorter.
    var scale: Int?
    /// Shows each step's number under its block, where it fits.
    var showsNumbers = false
    /// The segment estimated to be playing: highlighted, the others dimmed.
    var activeID: Int?

    var body: some View {
        GeometryReader { proxy in
            let total = max(segments.reduce(0) { $0 + $1.drawnMilliseconds }, scale ?? 0, 1)
            let spacing: CGFloat = 1
            let available = max(proxy.size.width - spacing * CGFloat(max(segments.count - 1, 0)), 0)
            HStack(alignment: .top, spacing: spacing) {
                ForEach(segments) { segment in
                    let width = max(available * CGFloat(segment.drawnMilliseconds) / CGFloat(total), 2)
                    VStack(spacing: 3) {
                        block(segment)
                            .frame(height: height, alignment: .bottom)
                            .opacity(activeID == nil || activeID == segment.id ? 1 : 0.35)
                            .overlay {
                                if activeID == segment.id {
                                    RoundedRectangle(cornerRadius: 3)
                                        .strokeBorder(Color.primary, lineWidth: 2)
                                }
                            }
                        if showsNumbers {
                            Text(segment.number.map(String.init) ?? "")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(activeID == segment.id ? Color.primary : Color.secondary)
                                .lineLimit(1)
                                .fixedSize()
                                .frame(width: width)
                                .opacity(width >= 12 ? 1 : 0)
                        }
                    }
                    .frame(width: width)
                }
            }
            .frame(width: proxy.size.width, alignment: .leading)
        }
        .frame(height: height + (showsNumbers ? 18 : 0))
        .background(alignment: .topLeading) {
            Rectangle().fill(Color.secondary.opacity(0.35)).frame(height: 1).offset(y: height)
        }
        .animation(.easeOut(duration: 0.15), value: activeID)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue(accessibilityDescription)
    }

    @ViewBuilder
    private func block(_ segment: HapticTimelineSegment) -> some View {
        switch segment.kind {
        case .vibration(let strength):
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.pink.gradient)
                .frame(height: height * strength.relativeHeight)
        case .effect:
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.purple.opacity(segment.duration == nil ? 0.35 : 0.8))
                .overlay {
                    if segment.duration == nil {
                        RoundedRectangle(cornerRadius: 2)
                            .strokeBorder(Color.purple, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                .frame(height: height * 0.85)
        case .finalPulse:
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(Color.pink, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                .frame(height: height * 100 / 255)
        case .pause, .wait:
            Capsule()
                .fill(Color.secondary.opacity(0.3))
                .frame(height: 4)
        }
    }

    private var accessibilityDescription: String {
        segments.map { segment in
            let length = segment.duration.map { "\($0.milliseconds) milliseconds" } ?? "length not documented"
            let prefix = segment.number.map { "Step \($0): " } ?? ""
            let text = switch segment.kind {
            case .vibration(let strength): "\(strength.title) vibration, \(length)"
            case .pause, .wait: "silent pause, \(length)"
            case .effect(let effect): "\(effect.title.spokenText), \(length)"
            case .finalPulse: "weak end pulse added by the firmware, \(length)"
            }
            return prefix + text + (segment.id == activeID ? ", playing" : "")
        }
        .joined(separator: "; ")
    }
}

extension XRCVibration.Strength {
    /// The drawn height: the drive amplitude firmware 2.1.x asks for (150, 200 and 250 of 255). Nominal, not
    /// a measured vibration.
    var relativeHeight: CGFloat {
        switch self {
        case .light: 150 / 255
        case .medium: 200 / 255
        case .strong: 250 / 255
        }
    }
}

#Preview {
    HapticTimelineView(segments: HapticTimelineSegment.segments(
        of: .success, version: .vibrationSteps, finalPulse: .milliseconds(20)), showsNumbers: true, activeID: 1)
        .padding()
}
#endif
