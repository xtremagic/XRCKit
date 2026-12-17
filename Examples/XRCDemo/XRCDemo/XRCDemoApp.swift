import SwiftUI

@main
struct XRCDemoApp: App {
    @State private var session = DemoSession()

    var body: some Scene {
        WindowGroup {
            RootView(session: session)
                #if DEBUG
                .task { CalibrationSynthetic.handleLaunchArguments(log: session.model.log) }
                #endif
        }
    }
}
