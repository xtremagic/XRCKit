import SwiftUI
import XRCKit

struct RemoteScreen: View {
    @Bindable var model: DemoModel
    @State private var isConfirmingForget = false

    private var remote: XRCRemote { model.remote }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    header
                }
                connectionSection
                if remote.selection != nil {
                    deviceSection
                    vibrationSection
                    identifySection
                }
            }
            .navigationTitle("Remote")
            .confirmationDialog("Forget \(remote.selection?.name ?? "remote")?", isPresented: $isConfirmingForget,
                                titleVisibility: .visible) {
                Button("Forget Remote", role: .destructive) { model.forget() }
            } message: {
                Text("XRCDemo disconnects and no longer remembers this remote. You can choose it again later.")
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "button.programmable")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(remote.selection?.name ?? "No Remote")
                .font(.title2.weight(.semibold))
            if remote.selection != nil {
                StatusBadge(title: remote.connectionState.title, symbol: remote.connectionState.symbol,
                            tint: remote.connectionState.tint)
            }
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
                Label("Bluetooth", systemImage: remote.availability.symbol)
            }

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
            Task { await model.chooseRemote() }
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
        if remote.selection == nil, let error = model.commandError {
            Text(error).foregroundStyle(.red)
        } else if let explanation = remote.availability.explanation {
            Text(explanation)
        } else if remote.selection == nil {
            Text("The system shows the XRC remotes nearby. Turn your remote on, then choose it.")
        } else if remote.connectionState == .waitingForRemote {
            Text("XRCDemo connects as soon as this remote is in range and awake. It never connects to another remote.")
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
                Text("Reported once connected.")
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
            "XRCKit's maintainers checked this firmware version."
        case .assumedCompatible:
            "Same protocol as a checked version, but this version wasn't checked itself."
        case .unsupported:
            "XRCKit can't use this firmware: commands are refused and no event is delivered."
        @unknown default:
            device.support.description
        }
    }

    // MARK: Commands

    private var canCommand: Bool { remote.connectionState == .connected }

    private func unavailableReason(for feature: XRCFeature) -> String? {
        guard canCommand else { return "Connect the remote to use this." }
        guard remote.device?.capabilities.supports(feature) == true else {
            return "This remote doesn't support \(feature.title.lowercased())."
        }
        return nil
    }

    private var vibrationSection: some View {
        Section {
            Picker("Strength", selection: $model.vibrationStrength) {
                ForEach(XRCVibration.Strength.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading) {
                ValueRow(title: "Duration", value: "\(Int(model.vibrationDuration)) ms")
                Slider(value: $model.vibrationDuration, in: 20...2000, step: 20) {
                    Text("Duration")
                } minimumValueLabel: {
                    Text("20 ms").font(.caption)
                } maximumValueLabel: {
                    Text("2 s").font(.caption)
                }
                .accessibilityValue("\(Int(model.vibrationDuration)) milliseconds")
            }

            Button {
                Task { await model.vibrate() }
            } label: {
                Label("Vibrate", systemImage: "waveform")
                    .frame(maxWidth: .infinity)
            }
            .primaryAction()
            .disabled(unavailableReason(for: .vibration) != nil)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } header: {
            Text("Vibration")
        } footer: {
            if let reason = unavailableReason(for: .vibration) {
                Text(reason)
            } else if let error = model.commandError {
                Text(error).foregroundStyle(.red)
            } else {
                Text("Sent only when you tap Vibrate. Durations are rounded to 20 ms.")
            }
        }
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
            Text("Shows the remote's name on its screen for 3 seconds, if it has one, and pulses three times, so you can tell which remote XRCDemo uses.")
        }
    }
}

#Preview {
    RemoteScreen(model: DemoModel())
}
