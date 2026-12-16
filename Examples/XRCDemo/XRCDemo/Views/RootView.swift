import SwiftUI

struct RootView: View {
    @Bindable var session: DemoSession
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let model = session.model
        TabView {
            Tab("Remote", systemImage: "dot.radiowaves.left.and.right") {
                RemoteScreen(model: model)
            }
            Tab("Live Events", systemImage: "hand.tap") {
                LiveEventsScreen(model: model)
            }
            Tab("Haptics", systemImage: "waveform") {
                HapticsScreen(model: model)
            }
            Tab("Screen", systemImage: "text.rectangle") {
                ScreenTab(model: model)
            }
            Tab("Motion", systemImage: "gyroscope") {
                MotionScreen(monitor: model.motion, model: model)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        // A new model per mode: every screen starts again from it.
        .id(session.generation)
        .environment(session)
        .inspector(isPresented: $session.isShowingVirtualControls) {
            if let virtual = session.virtualRemote, let simulator = session.simulator {
                VirtualRemotePanel(virtual: virtual, simulator: simulator, remote: model.remote,
                                   pitch: $session.virtualPitch, roll: $session.virtualRoll) {
                    session.isShowingVirtualControls = false
                }
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                .inspectorColumnWidth(min: 320, ideal: 380, max: 460)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.sceneBecame("active")
            case .inactive: model.sceneBecame("inactive")
            case .background: model.sceneBecame("in background")
            @unknown default: break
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
