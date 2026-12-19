import SwiftUI
import XRCKitUI

/// XRCKitUI's dashboard, plus what only XRCDemo has: the choice between a physical and a virtual remote,
/// and in virtual mode the Virtual Remote button and panel.
struct RootView: View {
    @Bindable var session: DemoSession

    var body: some View {
        dashboard
            // A new model per mode: every screen starts again from it.
            .id(session.generation)
            .inspector(isPresented: $session.isShowingVirtualControls) {
                if let virtual = session.virtualRemote, let simulator = session.simulator {
                    VirtualRemotePanel(virtual: virtual, simulator: simulator, remote: session.model.remote,
                                       pitch: $session.virtualPitch, roll: $session.virtualRoll) {
                        session.isShowingVirtualControls = false
                    }
                    .presentationDetents([.medium, .large])
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                    .inspectorColumnWidth(min: 320, ideal: 380, max: 460)
                }
            }
    }

    @ViewBuilder
    private var dashboard: some View {
        // In virtual mode every tab shows the Virtual Remote button: the mode is always visible.
        if session.mode == .virtual {
            XRCDashboard(model: session.model) {
                VirtualRemoteButton { session.isShowingVirtualControls.toggle() }
            } remoteSection: {
                ModeSection(session: session)
            }
        } else {
            XRCDashboard(model: session.model, remoteSection: {
                ModeSection(session: session)
            })
        }
    }
}

/// The Remote tab's Mode section: a physical remote or a virtual one.
private struct ModeSection: View {
    let session: DemoSession

    var body: some View {
        Section {
            Picker("Remote", selection: Binding(get: { session.mode }, set: { session.switchMode(to: $0) })) {
                ForEach(RemoteMode.allCases) { mode in
                    Label(mode.shortTitle, systemImage: mode.symbol).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if session.mode == .virtual {
                Button("Open Virtual Remote", systemImage: "slider.horizontal.3") {
                    session.isShowingVirtualControls = true
                }
            }
        } header: {
            Text("Mode")
        } footer: {
            switch session.mode {
            case .physical:
                Text("An XRC remote, over Bluetooth.")
            case .virtual:
                Text("A remote simulated by XRCKitTesting with firmware 2.1.2's behavior: no Bluetooth, no permission, works in the Simulator. It runs XRCKit's real code, but proves nothing about real hardware.")
            }
        }
    }
}

#Preview("Physical") {
    RootView(session: DemoSession(mode: .physical, defaults: UserDefaults(suiteName: "XRCDemoPreview")!))
}

#Preview("Virtual") {
    RootView(session: DemoSession(mode: .virtual, defaults: UserDefaults(suiteName: "XRCDemoPreview")!))
}
