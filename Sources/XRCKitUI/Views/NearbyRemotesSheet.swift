#if os(iOS)
import SwiftUI
import XRCKit

/// The remotes advertising nearby, for apps in ``XRCSelectionMode/coreBluetooth`` mode: the app's own list
/// instead of the system's accessory picker. Scanning runs while the sheet is shown and the app is active.
struct NearbyRemotesSheet: View {
    let model: XRCDashboardModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var remotes: [XRCNearbyRemote] = []
    @State private var isChoosing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if remotes.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Searching…").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(remotes) { nearby in
                        Button {
                            choose(nearby)
                        } label: {
                            NearbyRemoteRow(remote: nearby)
                        }
                        .disabled(isChoosing)
                    }
                } header: {
                    Text("Nearby Remotes")
                } footer: {
                    Text("Hold your remote's button to find it: it's marked Held. A remote in use by another device doesn't appear.")
                }
            }
            .navigationTitle("Choose Remote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            // A new scan each time the app becomes active; ended when the sheet closes, the app leaves, the
            // Remote tab is no longer in use or an exclusive operation starts.
            .task(id: isScanning) {
                guard isScanning else { return }
                for await list in model.remote.nearbyRemotes() {
                    remotes = list
                }
            }
        }
    }

    private var isScanning: Bool {
        scenePhase == .active && model.activity.isActive(.remote) && model.exclusiveOperation == nil
    }

    private func choose(_ nearby: XRCNearbyRemote) {
        isChoosing = true
        Task {
            await model.choose(nearby)
            isChoosing = false
            dismiss()
        }
    }
}

private struct NearbyRemoteRow: View {
    let remote: XRCNearbyRemote

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(remote.name).foregroundStyle(Color.primary)
                Text(remote.id.uuidString.prefix(8))
                    .font(.caption.monospaced())
                    .foregroundStyle(Color.secondary)
            }
            Spacer()
            if remote.isButtonHeld {
                StatusBadge(title: "Held", symbol: "hand.point.down.fill", tint: .orange)
            }
            Text("\(remote.signalStrength) dBm")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(Color.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
