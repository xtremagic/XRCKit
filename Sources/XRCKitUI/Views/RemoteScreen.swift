#if os(iOS)
import SwiftUI
import XRCKit

struct RemoteScreen: View {
    @Bindable var model: XRCDashboardModel
    @State private var isConfirmingForget = false
    @State private var isChoosingNearby = false
    @Environment(\.dashboardRemoteSection) private var hostSection

    private var remote: XRCRemote { model.remote }
    private var status: RemoteStatus { RemoteStatus(remote) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    header
                }
                if let hostSection {
                    hostSection
                }
                connectionSection
                if let settings = model.settings, !model.isVirtual {
                    settingsSection(settings)
                }
                if remote.selection != nil {
                    deviceSection
                    identifySection
                }
            }
            .navigationTitle("Remote")
            .sheet(isPresented: $isChoosingNearby) {
                NearbyRemotesSheet(model: model)
            }
            .logButton(model: model)
            .confirmationDialog("Forget \(remote.selection?.name ?? "remote")?", isPresented: $isConfirmingForget,
                                titleVisibility: .visible) {
                Button("Forget Remote", role: .destructive) { model.forget() }
            } message: {
                Text("\(appName) disconnects and no longer remembers this remote. You can choose it again later.")
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: model.isVirtual ? "cube.transparent" : "button.programmable")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            if model.isVirtual {
                StatusBadge(title: "Virtual Remote", symbol: "cube.transparent", tint: .purple)
            }
            Text(remote.selection?.name ?? "No Remote")
                .font(.title2.weight(.semibold))
            StatusBadge(title: status.title, symbol: status.symbol, tint: status.tint)
            if remote.isVibrating {
                Label("Vibrating", systemImage: "waveform")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: Connection

    private var connectionSection: some View {
        Section {
            LabeledContent {
                Text(remote.availability.title).foregroundStyle(remote.availability.tint)
            } label: {
                Label(model.isVirtual ? "Simulated Bluetooth" : "Bluetooth", systemImage: remote.availability.symbol)
            }

            Group {
                if remote.selection == nil {
                    chooseButton(title: "Choose Remote…", primary: true)
                } else {
                    if remote.connectionState.isActive {
                        Button("Disconnect", systemImage: "xmark.circle") { model.disconnect() }
                    } else {
                        Button("Connect", systemImage: "link") { model.connect() }
                            .bold()
                    }
                    chooseButton(title: "Choose Another Remote…", primary: false)
                    Button("Forget Remote…", systemImage: "trash", role: .destructive) { isConfirmingForget = true }
                }
            }
            .disabled(model.exclusiveOperation != nil)
            if let last = remote.lastDisconnection {
                ValueRow(title: "Last disconnection",
                         value: "\(last.reason.description.capitalized), \(last.date.formatted(date: .omitted, time: .standard))")
            }
        } header: {
            Text("Connection")
        } footer: {
            connectionFooter
        }
    }

    private func chooseButton(title: String, primary: Bool) -> some View {
        Button {
            if remote.selectionMode == .coreBluetooth {
                isChoosingNearby = true
            } else {
                Task { await model.chooseRemote() }
            }
        } label: {
            HStack {
                Label(title, systemImage: "plus.circle")
                if model.isSelecting {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .fontWeight(primary ? .semibold : .regular)
        .disabled(model.isSelecting)
    }

    @ViewBuilder
    private var connectionFooter: some View {
        if let operation = model.exclusiveOperation {
            Label(operation, systemImage: "lock.fill").foregroundStyle(.orange)
        } else if remote.selection == nil, let error = model.commandError {
            Text(error).foregroundStyle(.red)
        } else if model.isVirtual, remote.selection == nil || remote.availability != .notStarted,
                  let explanation = remote.availability.virtualExplanation {
            Text(explanation)
        } else if remote.selection == nil || remote.availability != .notStarted,
                  let explanation = remote.availability.explanation {
            Text(explanation)
        } else if remote.selection == nil, model.isVirtual {
            Text("Choosing selects the virtual remote at once.")
        } else if remote.selection == nil {
            Text("Turn your remote on, then choose it from the list.")
        } else {
            switch status {
            case .waitingForRemote where !model.isVirtual:
                Text("\(appName) connects when your remote is in range and not in use by another device. Press its button to wake it.")
            case .waitingForRemote:
                Text("Turn the virtual remote on or bring it in range in the Virtual Remote panel.")
            case .disconnected:
                if let disconnectedExplanation {
                    Text(disconnectedExplanation)
                }
            case .connected where model.connectsAutomatically && !model.isVirtual:
                Text("\(appName) reconnects automatically if the connection drops. After you disconnect, it waits until you tap Connect.")
            default:
                EmptyView()
            }
        }
    }

    private var disconnectedExplanation: String? {
        switch model.idleReason {
        case .disconnectedByUser:
            "You disconnected this remote. \(appName) won't reconnect until you tap Connect."
        case .autoConnectOff:
            "Auto Connect is off. Tap Connect to use this remote."
        case .pausedInBackground:
            "Released while \(appName) was in the background. It reconnects when you return."
        case nil:
            nil
        }
    }

    // MARK: Settings

    private func settingsSection(_ settings: XRCDashboardSettings) -> some View {
        @Bindable var settings = settings
        return Section {
            Toggle(isOn: $settings.connectsAutomatically) {
                Label("Auto Connect", systemImage: "link.badge.plus")
            }
            Toggle(isOn: $settings.releasesRemoteInBackground) {
                Label("Release in Background", systemImage: "moon.zzz")
            }
        } header: {
            Text("Connection Settings")
        } footer: {
            Text("Auto Connect connects to your remote each time \(appName) opens. Release in Background frees the remote while \(appName) is in the background, so it can sleep or connect to another device." + (settings.note.map { " " + $0 } ?? ""))
        }
    }

    // MARK: Device

    @ViewBuilder
    private var deviceSection: some View {
        Section {
            if let device = remote.device {
                ValueRow(title: "Firmware", value: device.firmwareVersion ?? "Not reported")
                ValueRow(title: "Support", value: device.support.title)
                if device.isUpdateRecommended {
                    ValueRow(title: "Newer firmware", value: "Recommended")
                }
                DisclosureGroup("Capabilities (\(device.capabilities.features.count))") {
                    ForEach(XRCFeature.allCases, id: \.self) { feature in
                        let supported = device.capabilities.supports(feature)
                        Label {
                            Text(feature.title)
                        } icon: {
                            Image(systemName: supported ? "checkmark.circle.fill" : "minus.circle")
                                .foregroundStyle(supported ? Color.green : Color.secondary)
                        }
                        .accessibilityValue(supported ? "Supported" : "Not available")
                    }
                }
            } else {
                Text("Available once connected.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Device")
        } footer: {
            if let device = remote.device {
                Text(supportExplanation(device))
            }
        }
    }

    private func supportExplanation(_ device: XRCDeviceInfo) -> String {
        switch device.support {
        case .verified:
            "This firmware version was tested with XRCKit."
        case .assumedCompatible:
            "This firmware version wasn't tested, but uses the same protocol as a tested one."
        case .unsupported:
            "This firmware isn't supported. The remote won't respond to commands or send events."
        @unknown default:
            device.support.description
        }
    }

    // MARK: Commands

    private var canCommand: Bool { remote.connectionState == .connected }

    private func unavailableReason(for feature: XRCFeature) -> String? {
        if let operation = model.exclusiveOperation { return operation }
        guard canCommand else { return "Connect the remote to identify it." }
        guard remote.device?.capabilities.supports(feature) == true else {
            return "This remote doesn't support \(feature.title.lowercased())."
        }
        return nil
    }

    private var identifySection: some View {
        Section {
            Button {
                Task { await model.identify() }
            } label: {
                HStack {
                    Label("Identify Remote", systemImage: "sparkle.magnifyingglass")
                    if model.isIdentifying {
                        Spacer()
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .secondaryAction()
            .disabled(unavailableReason(for: .vibration) != nil || model.isIdentifying)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } header: {
            Text("Identification")
        } footer: {
            if let reason = unavailableReason(for: .vibration) {
                Text(reason)
            } else if let error = model.commandError {
                Text(error).foregroundStyle(.red)
            } else {
                Text("The remote pulses and shows its name, so you can tell which one is connected.")
            }
        }
    }
}

#Preview {
    RemoteScreen(model: XRCDashboardModel())
}
#endif
