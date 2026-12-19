#if os(iOS)
import Observation

/// The dashboard's five tabs.
enum DashboardTab: Hashable, CaseIterable { case remote, liveEvents, haptics, screen, motion }

/// Which tab is shown and whether the dashboard is in use: the one source the model reads to decide what
/// runs (``XRCDashboardModel/activityChanged()``).
///
/// A tab's own sheets and pushed screens (Log, Nearby Remotes, Pattern Editor, Effect Library…) leave it
/// unchanged: they belong to the tab in use. Disconnections and reconnections leave it unchanged too, so a
/// reconnection never restarts a hidden tab's work.
@MainActor
@Observable
final class DashboardActivity {
    /// Written by ``XRCDashboard``'s tab view.
    var selectedTab: DashboardTab = .remote { didSet { if selectedTab != oldValue { onChange?() } } }
    /// False only in the background: an inactive app still shows the dashboard.
    var isForeground = true { didSet { if isForeground != oldValue { onChange?() } } }
    /// The host app shows its own screen over the dashboard.
    var isCovered = false { didSet { if isCovered != oldValue { onChange?() } } }
    /// Set by ``XRCDashboardModel/close()``.
    var isClosed = false { didSet { if isClosed != oldValue { onChange?() } } }

    /// Called after each change: the model reconciles what runs.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    /// The one tab doing its work, or nil (background, covered, closed).
    var activeTab: DashboardTab? { (isClosed || !isForeground || isCovered) ? nil : selectedTab }

    func isActive(_ tab: DashboardTab) -> Bool { activeTab == tab }
}

extension XRCDashboardModel {
    /// Set it while the app shows its own screen (a sheet, a full-screen cover) over the dashboard: the
    /// dashboard's tabs then do no work of their own (no test events recorded, no sensors, no animations),
    /// as when the app is in the background: a haptic Loop and Auto Send stop for good. The connection is
    /// left as it is. Set it back to `false` when the app's screen goes away: the shown tab resumes at once,
    /// except what the user must start again (Loop, Auto Send).
    public var isCovered: Bool {
        get { activity.isCovered }
        set { activity.isCovered = newValue }
    }
}
#endif
