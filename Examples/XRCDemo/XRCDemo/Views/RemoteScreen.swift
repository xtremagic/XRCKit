import SwiftUI
import XRCKit

struct RemoteScreen: View {
    @Bindable var model: DemoModel
    @State private var isConfirmingForget = false
    @Environment(DemoSession.self) private var session: DemoSession?

    private var remote: XRCRemote { model.remote }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    header
                }
                if let session {
                    modeSection(session)
                }
                connectionSection
                if remote.selection != nil {
                    deviceSection
                    identifySection
                }
            }
            .navigationTitle("Remote")
            .logButton(model: model)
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
            Image(systemName: model.mode == .virtual ? "cube.transparent" : "button.programmable")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            if model.mode == .virtual {
                StatusBadge(title: "Virtual Remote", symbol: "cube.transparent", tint: .purple)
            }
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

    // MARK: Mode

    private func modeSection(_ session: DemoSession) -> some View {
        Section {
            Picker("Remote", selection: Binding(get: { session.mode }, set: { session.switchMode(to: $0) })) {
                ForEach(RemoteMode.allCases) { mode in
                    Label(mode.shortTitle, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if model.mode == .virtual {
                Button("Open Virtual Remote", systemImage: "slider.horizontal.3") {
                    session.isShowingVirtualControls = true
                }
            }
        } header: {
            Text("Mode")
        } footer: {
            switch model.mode {
            case .physical:
                Text("An XRC remote, over Bluetooth.")
            case .virtual:
                Text("A remote simulated by XRCKitTesting with firmware 2.1.2's behavior: no Bluetooth, no permission, works in the Simulator. It runs XRCKit's real code, but proves nothing about real hardware.")
            }
        }
    }

    // MARK: Connection

    private var connectionSection: some View {
        Section {
            LabeledContent {
                Text(remote.availability.title).foregroundStyle(remote.availability.tint)
            } label: {
                Label(model.mode == .virtual ? "Simulated Bluetooth" : "Bluetooth", systemImage: remote.availability.symbol)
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
        } else if model.mode == .virtual, let explanation = remote.availability.virtualExplanation {
            Text(explanation)
        } else if let explanation = remote.availability.explanation {
            Text(explanation)
        } else if remote.selection == nil, model.mode == .virtual {
            Text("The virtual remote stands in for the system's picker: choosing selects it at once.")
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
                Text("Shows the remote's name on its screen for 3 seconds, if it has one, and pulses three times, so you can tell which remote XRCDemo uses. Vibrations and patterns are in the Haptics tab.")
            }
        }
    }
}

#Preview {
    RemoteScreen(model: DemoModel())
}
