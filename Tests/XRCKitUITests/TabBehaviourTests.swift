#if os(iOS)
import Foundation
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// Only the tab in use does its work: Live Events records events only while it is shown, a hidden Screen tab
/// sends nothing and a vibration started on Haptics ends normally while another tab is shown. Settings,
/// selections and results stay; coming back needs nothing from the user.
@MainActor
struct TabBehaviourTests {
    private func connected(tab: DashboardTab = .liveEvents) async throws
        -> (XRCSimulator, XRCVirtualRemote, XRCDashboardModel) {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 200))
        model.activity.selectedTab = tab
        await simulator.settle()
        return (simulator, virtual, model)
    }

    private func press(_ virtual: XRCVirtualRemote, times: Int) {
        for _ in 0..<times {
            virtual.pressButton()
            virtual.releaseButton()
        }
    }

    private func eventEntries(_ model: XRCDashboardModel) -> Int {
        model.log.entries.filter { $0.category == .event }.count
    }

    // MARK: Live Events

    @Test func eventsReceivedOnAnotherTabAreNeverRecordedNorReplayed() async throws {
        let (simulator, virtual, model) = try await connected()
        var passedOn = 0
        model.onEvent = { _ in passedOn += 1 }
        press(virtual, times: 6)   // 12 events
        await simulator.settle()
        #expect(model.totalEvents == 12)
        #expect(eventEntries(model) == 12)
        let pulses = model.pulses

        model.activity.selectedTab = .screen
        press(virtual, times: 3)
        await simulator.settle()
        #expect(model.totalEvents == 12)
        #expect(model.pulses == pulses, "no pulse, so no animation, while hidden")
        #expect(eventEntries(model) == 12, "no test-event logging while hidden")
        #expect(model.remote.isButtonPressed == false, "the remote's state stays known: XRCKit keeps it")

        model.activity.selectedTab = .liveEvents
        await simulator.settle()
        #expect(model.totalEvents == 12, "12, not 15: nothing is replayed")
        #expect(model.counts[.buttonPressed] == 6)
        #expect(passedOn == 12)

        // Recording resumes at once, without any action.
        press(virtual, times: 1)
        await simulator.settle()
        #expect(model.totalEvents == 14)
        #expect(passedOn == 14)
    }

    @Test func aTapWaitingForItsWindowWhenTheTabIsLeftIsNeverDelivered() async throws {
        let (simulator, virtual, model) = try await connected()
        #expect(model.tapMode == .exclusive)
        virtual.tap()
        await simulator.settle()
        #expect(model.counts[.tap, default: 0] == 0, "held for the double-tap window")

        model.activity.selectedTab = .haptics
        await simulator.advance(by: .seconds(1))
        model.activity.selectedTab = .liveEvents
        await simulator.advance(by: .seconds(1))
        #expect(model.counts[.tap, default: 0] == 0)
        #expect(model.totalEvents == 0)
        #expect(eventEntries(model) == 0)

        // Left and shown again within the window: the old period's tap is dropped too.
        virtual.tap()
        await simulator.settle()
        model.activity.selectedTab = .screen
        model.activity.selectedTab = .liveEvents
        await simulator.advance(by: .seconds(1))
        #expect(model.totalEvents == 0)

        virtual.tap()
        await simulator.advance(by: .seconds(1))
        #expect(model.counts[.tap] == 1)
        #expect(model.totalEvents == 1)
    }

    @Test func rapidSwitchesNeverOpenTwoStreams() async throws {
        let (simulator, virtual, model) = try await connected()
        var passedOn = 0
        model.onEvent = { _ in passedOn += 1 }
        for tab in [DashboardTab.remote, .liveEvents, .haptics, .liveEvents, .liveEvents, .screen, .liveEvents] {
            model.activity.selectedTab = tab
            model.activityChanged()
            model.activityChanged()
        }
        await simulator.settle()
        virtual.pressButton()
        await simulator.settle()
        #expect(model.totalEvents == 1)
        #expect(passedOn == 1)
        #expect(eventEntries(model) == 1)
    }

    @Test func backgroundAndACoveringScreenStopTheRecording() async throws {
        let (simulator, virtual, model) = try await connected()
        model.sceneChanged(to: .inactive)
        press(virtual, times: 1)
        await simulator.settle()
        #expect(model.totalEvents == 2, "inactive still shows the dashboard")

        model.sceneChanged(to: .background)
        press(virtual, times: 1)
        await simulator.settle()
        #expect(model.totalEvents == 2)
        model.sceneChanged(to: .active)
        await simulator.settle()
        press(virtual, times: 1)
        await simulator.settle()
        #expect(model.totalEvents == 4)

        model.isCovered = true
        #expect(model.activity.activeTab == nil)
        press(virtual, times: 1)
        await simulator.settle()
        #expect(model.totalEvents == 4)
        model.isCovered = false
        press(virtual, times: 1)
        await simulator.settle()
        #expect(model.totalEvents == 6)
    }

    @Test func aTapModeChosenWhileHiddenAppliesOnReturn() async throws {
        let (simulator, virtual, model) = try await connected(tab: .remote)
        model.tapMode = .immediate
        virtual.tap()
        await simulator.settle()
        #expect(model.totalEvents == 0)
        model.activity.selectedTab = .liveEvents
        virtual.tap()
        await simulator.settle()
        #expect(model.counts[.tap] == 1, "immediate: delivered without waiting for the window")
        #expect(model.tapMode == .immediate)
    }

    @Test func aReconnectionNeverStartsAHiddenTabsWork() async throws {
        let (simulator, virtual, model) = try await connected(tab: .screen)
        virtual.powerOff()
        await simulator.settle()
        virtual.powerOn()
        await simulator.advance(by: .seconds(5))
        #expect(model.remote.connectionState == .connected)
        press(virtual, times: 1)
        await simulator.settle()
        #expect(model.totalEvents == 0)
        #expect(!model.motion.isActive)
    }

    @Test func onlyTheMotionTabActivatesTheMotionMonitor() async throws {
        let (simulator, _, model) = try await connected(tab: .remote)
        #expect(!model.motion.isActive)
        model.activity.selectedTab = .motion
        #expect(model.motion.isActive)
        model.sceneChanged(to: .background)
        #expect(!model.motion.isActive)
        model.sceneChanged(to: .active)
        #expect(model.motion.isActive)
        model.close()
        await simulator.settle()
        #expect(!model.motion.isActive)
        #expect(model.activity.activeTab == nil)
    }

    // MARK: Haptics

    @Test(.timeLimit(.minutes(1)))
    func aVibrationStartedOnHapticsEndsNormallyWhileHidden() async throws {
        let (simulator, virtual, model) = try await connected(tab: .haptics)
        model.vibrationStrength = .strong
        model.vibrationDuration = 400
        try await simulator.run { await model.vibrate() }
        #expect(model.remote.haptics.current != nil)

        model.activity.selectedTab = .screen
        await simulator.advance(by: .seconds(2))
        #expect(model.remote.haptics.current == nil, "ended while away: never shown as playing on return")
        #expect(model.remote.haptics.lastPlayback?.end != nil)
        #expect(model.log.entries.contains { $0.category == .haptics && $0.title.hasSuffix(" ended") },
                "the end of an operation in progress is still followed and logged")

        model.activity.selectedTab = .haptics
        await simulator.advance(by: .seconds(2))
        #expect(virtual.playbacks.count == 1, "nothing is played again on return")
        #expect(model.vibrationStrength == .strong && model.vibrationDuration == 400)
    }

    // MARK: Screen

    @Test func returningToScreenSendsNothingAndKeepsEverything() async throws {
        let (simulator, virtual, model) = try await connected(tab: .screen)
        model.liveScreenUpdates = true
        model.screenDraft = "ABC"
        await simulator.advance(by: .seconds(1))
        #expect(virtual.screen.content == .text("ABC"))
        model.screenImageEditor.card = ScreenPlayingCard(rank: .queen, suit: .hearts)
        model.screenImageEditor.threshold = 0.3
        await model.screenImageEditor.waitForPreparation()
        let sent = virtual.screen.history.count
        let requested = model.requestedScreenContent

        for tab in [DashboardTab.remote, .liveEvents, .haptics, .motion, .screen] {
            model.activity.selectedTab = tab
            await simulator.advance(by: .milliseconds(500))
        }
        model.sceneChanged(to: .background)
        model.sceneChanged(to: .active)
        await simulator.advance(by: .seconds(1))

        #expect(virtual.screen.history.count == sent, "nothing is sent by leaving or coming back")
        #expect(virtual.screen.content == .text("ABC"), "the remote's screen isn't cleared on leaving")
        #expect(model.requestedScreenContent == requested)
        #expect(model.screenDraft == "ABC" && model.liveScreenUpdates)
        #expect(model.screenImageEditor.card == ScreenPlayingCard(rank: .queen, suit: .hearts))
        #expect(model.screenImageEditor.threshold == 0.3)
    }

    // MARK: Results

    @Test func resultsAndSettingsSurviveSwitchesAndOnlyResetClearsThem() async throws {
        let (simulator, virtual, model) = try await connected()
        press(virtual, times: 2)
        await simulator.settle()
        model.tapMode = .immediate
        for tab in DashboardTab.allCases { model.activity.selectedTab = tab }
        model.activity.selectedTab = .liveEvents
        await simulator.settle()
        #expect(model.totalEvents == 4)
        #expect(model.tapMode == .immediate)
        model.resetCounters()
        #expect(model.totalEvents == 0 && model.counts.isEmpty)
    }
}
#endif
