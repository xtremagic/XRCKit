import SwiftUI

struct RootView: View {
    let model: DemoModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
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
                ScreenTextScreen(model: model)
            }
            Tab("Motion", systemImage: "gyroscope") {
                MotionScreen(monitor: model.motion, model: model)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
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

#Preview {
    RootView(model: DemoModel())
}
