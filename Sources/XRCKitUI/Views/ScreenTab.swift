#if os(iOS)
import SwiftUI
import XRCKit

/// The remote's screen: texts, images or a drawing, and what XRCKit can and can't tell about them.
struct ScreenTab: View {
    @Bindable var model: XRCDashboardModel
    @State private var mode = Mode.text
    @State private var isEditing = false
    @State private var isOnScreen = false

    enum Mode: String, CaseIterable, Identifiable {
        case text = "Text", image = "Image", drawing = "Drawing"
        var id: Self { self }
    }

    private var remote: XRCRemote { model.remote }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Content", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch mode {
                case .text: ScreenTextSections(model: model, isEditing: $isEditing)
                case .image: ScreenImageSections(model: model)
                case .drawing: ScreenDrawingSections(model: model)
                }
                statusSection
            }
            .navigationTitle("Screen")
            .logButton(model: model)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: mode) { isEditing = false }
        }
        .onAppear { isOnScreen = true }
        .onDisappear { isOnScreen = false }
        .onChange(of: mode == .drawing && isOnScreen, initial: true) { _, isShown in
            model.screenDrawing.isShown = isShown
        }
    }

    private var statusSection: some View {
        Section {
            ValueRow(title: "Requested", value: model.requestedScreenContent?.logDescription ?? "Nothing yet")
            ValueRow(title: "Accepted by the remote",
                     value: remote.screen.lastContent?.logDescription ?? "Nothing on this connection")
            ValueRow(title: "Actual screen", value: "Not reported")
        } header: {
            Text("Status")
        } footer: {
            Text("The remote confirms what it receives, not what its screen shows. During a vibration, the screen updates once it ends.")
        }
    }
}

#Preview {
    ScreenTab(model: XRCDashboardModel())
}
#endif
