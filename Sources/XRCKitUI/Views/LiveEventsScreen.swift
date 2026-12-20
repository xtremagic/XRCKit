#if os(iOS)
import SwiftUI
import XRCKit

struct LiveEventsScreen: View {
    @Bindable var model: XRCDashboardModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var remote: XRCRemote { model.remote }

    /// The tab is shown (covered by the app's own screen included). Hidden, it builds no content, so the
    /// remote's button and magnet changes don't update it; shown again, it is built with the current state,
    /// without replaying anything.
    private var isShown: Bool { model.activity.selectedTab == .liveEvents }

    var body: some View {
        NavigationStack {
            ScrollView {
                if isShown {
                    content
                }
            }
            .navigationTitle("Live Events")
            .logButton(model: model) {
                Button("Reset Counters", systemImage: "arrow.counterclockwise") { model.resetCounters() }
                    .disabled(model.totalEvents == 0)
            }
        }
    }

    private var content: some View {
        VStack(spacing: 24) {
            if remote.connectionState != .connected {
                ContentUnavailableView {
                    Label("Not Connected", systemImage: "antenna.radiowaves.left.and.right.slash")
                } description: {
                    Text("Connect a remote in the Remote tab to see its events.")
                }
                .padding(.top, 8)
            }

            PhysicalButtonView(state: remote.isButtonPressed, pulse: model.pulses[.buttonPressed, default: 0])

            LazyVGrid(columns: columns, spacing: 12) {
                InputTile(title: "Magnet", symbol: remote.isMagnetDetected == true ? "sensor.fill" : "sensor",
                          value: magnetText, isUnknown: remote.isMagnetDetected == nil,
                          pulse: model.pulses[.magnetDetected, default: 0] + model.pulses[.magnetRemoved, default: 0])
                InputTile(title: "Tap", symbol: "hand.tap",
                          value: "\(model.counts[.tap, default: 0])", isUnknown: false,
                          pulse: model.pulses[.tap, default: 0])
                InputTile(title: "Double Tap", symbol: "hand.tap.fill",
                          value: "\(model.counts[.doubleTap, default: 0])", isUnknown: false,
                          pulse: model.pulses[.doubleTap, default: 0])
            }

            tapModeView

            countersView
        }
        .padding()
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
    }

    private var columns: [GridItem] {
        // One column at accessibility text sizes, so that labels stay readable.
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 3
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: count)
    }

    private var magnetText: String {
        switch remote.isMagnetDetected {
        case true?: "Detected"
        case false?: "Not detected"
        case nil: "Unknown"
        }
    }

    private var tapModeView: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Taps")
                .font(.headline)
            Picker("Tap mode", selection: $model.tapMode) {
                ForEach(XRCTapMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text("Exclusive waits a moment to tell a tap from a double tap. Immediate shows taps at once, but a double tap may also count as a tap.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var countersView: some View {
        VStack(alignment: .leading, spacing: 8) {
            ValueRow(title: "Events received", value: "\(model.totalEvents)", valueStyle: .primary)
                .font(.headline)
            ForEach(XRCEvent.Kind.allCases, id: \.self) { kind in
                ValueRow(title: kind.title, value: "\(model.counts[kind, default: 0])")
                    .font(.subheadline)
            }
            Text("Events are recorded only while this tab is shown.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// The remote's button: pressed, released, or unknown.
struct PhysicalButtonView: View {
    let state: Bool?
    let pulse: Int
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 150
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(state == true ? AnyShapeStyle(.tint) : AnyShapeStyle(.background.secondary))
                Circle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 3, dash: state == nil ? [8, 6] : []))
                    .foregroundStyle(state == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                if state == nil {
                    Image(systemName: "questionmark")
                        .font(.system(size: size * 0.3, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .scaleEffect(state == true && !reduceMotion ? 0.92 : 1)
            .shadow(color: .accentColor.opacity(state == true ? 0.35 : 0), radius: 16)
            .animation(.snappy(duration: 0.18), value: state)
            .phaseAnimator([false, true], trigger: pulse) { content, flashing in
                content.overlay(Circle().stroke(.tint, lineWidth: flashing ? 10 : 0).opacity(flashing ? 0.5 : 0))
            } animation: { flashing in
                flashing ? .easeOut(duration: 0.08) : .easeOut(duration: 0.45)
            }

            Text(stateText)
                .font(.title3.weight(.semibold))
                .foregroundStyle(state == nil ? .secondary : .primary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Remote button")
        .accessibilityValue(stateText)
    }

    private var stateText: String {
        switch state {
        case true?: "Pressed"
        case false?: "Released"
        case nil: "Unknown"
        }
    }
}

/// One input: its state or count, with a brief highlight at each event.
struct InputTile: View {
    let title: String
    let symbol: String
    let value: String
    let isUnknown: Bool
    let pulse: Int

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(isUnknown ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 96)
        .padding(.vertical, 8)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .phaseAnimator([false, true], trigger: pulse) { content, flashing in
            content.overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.tint.opacity(flashing ? 0.25 : 0))
            )
        } animation: { flashing in
            flashing ? .easeOut(duration: 0.08) : .easeOut(duration: 0.45)
        }
        .animation(.default, value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

#Preview {
    let model = XRCDashboardModel()
    model.activity.selectedTab = .liveEvents
    return LiveEventsScreen(model: model)
}
#endif
