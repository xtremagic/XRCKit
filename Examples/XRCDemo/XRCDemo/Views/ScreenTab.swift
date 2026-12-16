import SwiftUI
import XRCKit

/// The remote's screen: texts or images, and what XRCKit can and can't tell about them.
struct ScreenTab: View {
    @Bindable var model: DemoModel
    @State private var mode = Mode.text
    @State private var isEditing = false

    enum Mode: String, CaseIterable, Identifiable {
        case text = "Text", image = "Image"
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
                }
                statusSection
            }
            .navigationTitle("Screen")
            .logButton(model: model)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: mode) { isEditing = false }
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
            Text("The remote confirms it received a text or every byte of an image, not what its screen shows: it draws nothing while it vibrates, and the content appears afterwards.")
        }
    }
}

#Preview {
    ScreenTab(model: DemoModel())
}
