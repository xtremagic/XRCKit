#if os(iOS)
import SwiftUI

/// The motion sensors' state as Motion and Rotation Lab show it: Initializing… and Calibrating… with a small
/// progress indicator while the engine waits for readings or measures the gyroscope's offset, then Still or
/// Moving. Drawn like ``StatusBadge``.
struct SensorStatusBadge: View {
    enum Status: Equatable {
        case initializing
        case calibrating
        case still
        case moving

        var title: String {
            switch self {
            case .initializing: "Initializing…"
            case .calibrating: "Calibrating…"
            case .still: "Still"
            case .moving: "Moving"
            }
        }

        /// Whether the engine is getting ready: a progress indicator instead of a symbol.
        var isInProgress: Bool { self == .initializing || self == .calibrating }

        var symbol: String { self == .still ? "pause.circle" : "waveform.path" }

        var tint: Color {
            switch self {
            case .initializing: .secondary
            case .calibrating, .moving: .orange
            case .still: .green
            }
        }
    }

    let status: Status

    init(_ status: Status) {
        self.status = status
    }

    var body: some View {
        Label {
            Text(status.title)
        } icon: {
            if status.isInProgress {
                ProgressView()
                    .controlSize(.small)
                    .tint(status.tint)
            } else {
                Image(systemName: status.symbol)
            }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(status.tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(status.tint.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.title)
    }
}

#Preview {
    VStack(spacing: 12) {
        SensorStatusBadge(.initializing)
        SensorStatusBadge(.calibrating)
        SensorStatusBadge(.still)
        SensorStatusBadge(.moving)
    }
}

/// Icon and title side by side, without the icon column a List gives labels: badges in a row stay narrow.
struct BadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}
#endif
