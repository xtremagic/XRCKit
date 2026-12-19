#if os(iOS)
import SwiftUI
import XRCKit

/// A complete interface for an XRC remote, in five tabs: Remote, Live Events, Haptics, Screen and Motion,
/// with the log in a sheet from every tab.
///
/// ```swift
/// @main
/// struct MyApp: App {
///     @State private var model = XRCDashboardModel(remote: XRCRemote())
///
///     var body: some Scene {
///         WindowGroup {
///             XRCDashboard(model: model)
///         }
///     }
/// }
/// ```
///
/// The dashboard follows the app's life cycle: it logs it and, with ``XRCDashboardSettings``, releases the
/// remote in the background. Only the tab shown does its work (event stream, sensors, animations); the
/// others keep their settings and results and resume when shown again. While the app shows its own screen
/// over the dashboard, set ``XRCDashboardModel/isCovered``. An app can add one item to every tab's navigation
/// bar (`toolbar`) and sections at the top of the Remote tab (`remoteSection`), for its own features.
public struct XRCDashboard: View {
    @Bindable private var model: XRCDashboardModel
    private let toolbarItem: AnyView?
    private let remoteSection: AnyView?
    @Environment(\.scenePhase) private var scenePhase

    /// A dashboard for `model`'s remote, with, optionally, the app's own features.
    ///
    /// - Parameters:
    ///   - model: The dashboard's state and remote, kept by the app.
    ///   - toolbar: An item shown at the trailing end of every tab's navigation bar, after the tab's own
    ///     button, if it has one. A trailing closure goes here: `XRCDashboard(model: model) { Button(…) }`.
    ///   - remoteSection: Sections shown at the top of the Remote tab, under the remote's name.
    public init<Toolbar: View, RemoteSection: View>(
        model: XRCDashboardModel,
        @ViewBuilder toolbar: () -> Toolbar = { EmptyView() },
        @ViewBuilder remoteSection: () -> RemoteSection = { EmptyView() }
    ) {
        self.model = model
        // Nothing at all for an empty slot: no empty toolbar item, no extra spacing.
        toolbarItem = Toolbar.self == EmptyView.self ? nil : AnyView(toolbar())
        self.remoteSection = RemoteSection.self == EmptyView.self ? nil : AnyView(remoteSection())
    }

    /// `text.rectangle` exists from iOS 26 (SF Symbols 7); iOS 18 shows no icon for an unknown name.
    static var screenSymbol: String {
        if #available(iOS 26, *) { "text.rectangle" } else { "text.below.photo" }
    }

    public var body: some View {
        // The selection is the model's: it decides which tab works (`DashboardActivity`). Sheets and pushed
        // screens of a tab leave it unchanged.
        TabView(selection: Bindable(model.activity).selectedTab) {
            Tab("Remote", systemImage: "dot.radiowaves.left.and.right", value: DashboardTab.remote) {
                RemoteScreen(model: model)
            }
            Tab("Live Events", systemImage: "hand.tap", value: DashboardTab.liveEvents) {
                LiveEventsScreen(model: model)
            }
            Tab("Haptics", systemImage: "waveform", value: DashboardTab.haptics) {
                HapticsScreen(model: model)
            }
            Tab("Screen", systemImage: Self.screenSymbol, value: DashboardTab.screen) {
                ScreenTab(model: model)
            }
            Tab("Motion", systemImage: "gyroscope", value: DashboardTab.motion) {
                MotionScreen(monitor: model.motion, model: model)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .environment(\.dashboardToolbarItem, toolbarItem)
        .environment(\.dashboardRemoteSection, remoteSection)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.sceneChanged(to: .active)
            case .inactive: model.sceneChanged(to: .inactive)
            case .background: model.sceneChanged(to: .background)
            @unknown default: break
            }
        }
    }
}

extension EnvironmentValues {
    /// The app's own item for every tab's navigation bar.
    @Entry var dashboardToolbarItem: AnyView? = nil
    /// The app's own sections at the top of the Remote tab.
    @Entry var dashboardRemoteSection: AnyView? = nil
}

#Preview {
    XRCDashboard(model: XRCDashboardModel())
}
#endif
