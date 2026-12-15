import SwiftUI

@main
struct XRCDemoApp: App {
    @State private var model = DemoModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}
