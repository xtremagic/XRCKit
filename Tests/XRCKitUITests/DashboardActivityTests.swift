#if os(iOS)
import Testing
import XRCKitTesting
@testable import XRCKitUI

@MainActor
struct DashboardActivityTests {
    @Test func startsOnTheRemoteTabInUse() {
        let activity = DashboardActivity()
        #expect(activity.selectedTab == .remote)
        #expect(activity.activeTab == .remote)
        #expect(activity.isActive(.remote))
    }

    /// Every combination: the selected tab is active only in the foreground, uncovered and open.
    @Test(arguments: DashboardTab.allCases)
    func activeTabUnderEveryCombination(tab: DashboardTab) {
        let activity = DashboardActivity()
        activity.selectedTab = tab
        for isForeground in [true, false] {
            for isCovered in [true, false] {
                for isClosed in [true, false] {
                    activity.isForeground = isForeground
                    activity.isCovered = isCovered
                    activity.isClosed = isClosed
                    let expected: DashboardTab? = isForeground && !isCovered && !isClosed ? tab : nil
                    #expect(activity.activeTab == expected,
                            "foreground \(isForeground), covered \(isCovered), closed \(isClosed)")
                    for other in DashboardTab.allCases {
                        #expect(activity.isActive(other) == (other == expected))
                    }
                }
            }
        }
    }

    @Test func callsBackOnlyWhenAValueChanges() {
        let activity = DashboardActivity()
        var calls = 0
        activity.onChange = { calls += 1 }

        activity.selectedTab = .remote
        activity.isForeground = true
        activity.isCovered = false
        activity.isClosed = false
        #expect(calls == 0)

        activity.selectedTab = .motion
        activity.selectedTab = .motion
        #expect(calls == 1)
        activity.isForeground = false
        activity.isForeground = false
        #expect(calls == 2)
        activity.isCovered = true
        activity.isCovered = true
        #expect(calls == 3)
        activity.isClosed = true
        activity.isClosed = true
        #expect(calls == 4)
    }

    /// Hidden tabs keep their place: coming back shows the same tab, in use at once.
    @Test func coveringAndBackgroundKeepTheSelection() {
        let activity = DashboardActivity()
        activity.selectedTab = .liveEvents
        activity.isCovered = true
        #expect(activity.activeTab == nil)
        activity.isCovered = false
        #expect(activity.activeTab == .liveEvents)
        activity.isForeground = false
        #expect(activity.activeTab == nil)
        activity.isForeground = true
        #expect(activity.activeTab == .liveEvents)
    }

    /// The model's public `isCovered` is the activity's.
    @Test func modelForwardsIsCovered() {
        let simulator = XRCSimulator()
        let model = XRCDashboardModel(remote: simulator.makeRemote(), isVirtual: true)
        model.activity.selectedTab = .haptics
        #expect(model.isCovered == false)
        model.isCovered = true
        #expect(model.activity.isCovered)
        #expect(model.activity.activeTab == nil)
        model.isCovered = false
        #expect(model.activity.activeTab == .haptics)
        model.close()
    }

    @Test func closingTheModelEndsAllActivity() {
        let simulator = XRCSimulator()
        let model = XRCDashboardModel(remote: simulator.makeRemote(), isVirtual: true)
        model.activity.selectedTab = .motion
        model.close()
        #expect(model.activity.isClosed)
        #expect(model.activity.activeTab == nil)
        // A closed model stays inactive whatever is selected or uncovered.
        model.activity.selectedTab = .liveEvents
        model.isCovered = false
        #expect(model.activity.activeTab == nil)
    }
}
#endif
