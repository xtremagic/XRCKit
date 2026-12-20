#if os(iOS)
import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting
@testable import XRCKitUI

/// The dashboard's life cycle as a whole: only the tab in use does its work, whatever the order of tab switches,
/// scene phases, covering screens, disconnections and exclusive operations; nothing builds up, nothing is left
/// running, and the user's settings and results stay. Counted on XRCKit's own resources (event subscribers,
/// motion streams, Bluetooth notifications and writes of the simulated central), on XRCKitTesting's manual clock.
@MainActor
struct DashboardLifecycleTests {
    /// A dashboard connected to a virtual remote that plays motion as long as an app reads it.
    @MainActor struct Rig {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let model: XRCDashboardModel
        let central: SimulatedCentral
        /// Bluetooth notifications on while the dashboard does nothing (Event, Update Status…).
        let idleNotifications: Int

        var hubSubscribers: Int { model.remote.hub.subscriberCount }
        var motionStreams: Int { model.remote.motion.streamCount }
        var notifications: Int { central.notifying.values.map(\.count).reduce(0, +) }
        var writes: Int { central.writes.count }
        var sensorsStreaming: Bool { virtual.isStreamingAcceleration || virtual.isStreamingRotation }
        var eventEntries: Int { model.log.entries.filter { $0.category == .event }.count }
        var motionEntries: Int { model.log.entries.filter { $0.category == .motion }.count }

        func show(_ tab: DashboardTab) async {
            model.activity.selectedTab = tab
            await simulator.settle()
        }

        func press(_ times: Int) {
            for _ in 0..<times {
                virtual.pressButton()
                virtual.releaseButton()
            }
        }

        /// The three motion switches on, as the user sets them on the Motion tab.
        func motionSwitchesOn() async {
            let tab = model.activity.selectedTab
            await show(.motion)
            model.motion.isAccelerometerOn = true
            model.motion.isGyroscopeOn = true
            model.motion.isTurnsOn = true
            await simulator.settle()
            if tab != .motion { await show(tab) }
        }

        /// Waits until XRCKit has released the event streams the dashboard stopped, leaving at most `count`.
        ///
        /// A stream stopped after its task started is released at once, by the cancellation. One stopped
        /// before its task first ran (switches with no pause between them) is released when that task runs
        /// and finds itself cancelled, in the stream's iterator, which runs on the concurrent executor:
        /// `settle()` lets the main actor's work run, not that. Under load that can come after `settle()` returns.
        /// Bounded: a stream really left open fails the expectation that follows.
        func untilReleased(toAtMost count: Int) async {
            await until(hubSubscribers <= count)
        }

        /// Waits, at most 10 s of real time, until `condition` holds. For what passes through XRCKit's event
        /// stream, whose iterator runs on the concurrent executor (see `untilReleased(toAtMost:)`); the
        /// expectation that follows still fails if it never holds.
        func until(_ condition: @autoclosure () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(10)
            while !condition(), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }

        /// Nothing of the dashboard's own runs: no event subscriber, no motion stream, no optional notification.
        func expectIdle(_ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(hubSubscribers == 0, comment, sourceLocation: sourceLocation)
            #expect(motionStreams == 0, comment, sourceLocation: sourceLocation)
            // Fewer once the connection is released or paused: none of the optional ones in any case.
            #expect(notifications <= idleNotifications, comment, sourceLocation: sourceLocation)
            #expect(!sensorsStreaming, comment, sourceLocation: sourceLocation)
        }
    }

    /// Accelerometer readings, orientation changes, gyroscope readings and turns: the Motion tab's four streams.
    static let motionStreamCount = 4

    private func rig(isVirtual: Bool = true, settings: XRCDashboardSettings? = nil) async throws -> Rig {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let central = try #require(remote.backend.central as? SimulatedCentral)
        await simulator.settle()
        let idle = central.notifying.values.map(\.count).reduce(0, +)
        let model = XRCDashboardModel(remote: remote, isVirtual: isVirtual, settings: settings,
                                      log: EventLog(capacity: 10_000))
        await simulator.settle()
        virtual.startMotion(.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 1))
        return Rig(simulator: simulator, virtual: virtual, model: model, central: central, idleNotifications: idle)
    }

    // MARK: 1–3 Switching

    @Test func aSimpleSwitchStartsAndStopsOnlyTheShownTabsWork() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        rig.expectIdle("Remote shown at start: nothing of Live Events or Motion runs")

        await rig.show(.liveEvents)
        #expect(rig.hubSubscribers == 1)
        #expect(rig.motionStreams == 0)

        await rig.show(.motion)
        #expect(rig.hubSubscribers == 0)
        #expect(rig.motionStreams == Self.motionStreamCount)
        #expect(rig.virtual.isStreamingAcceleration && rig.virtual.isStreamingRotation)

        await rig.show(.haptics)
        rig.expectIdle()
        rig.virtual.stopMotion()
    }

    @Test func rapidSwitchesWithoutSettlingEndInTheLastTabsState() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        // No settling between switches: every start and stop happens back to back.
        for _ in 0..<25 {
            for tab in [DashboardTab.liveEvents, .motion, .screen, .motion, .liveEvents] {
                rig.model.activity.selectedTab = tab
            }
        }
        await rig.simulator.settle()
        await rig.untilReleased(toAtMost: 1)
        #expect(rig.hubSubscribers == 1)
        #expect(rig.motionStreams == 0)

        rig.model.activity.selectedTab = .motion
        rig.model.activity.selectedTab = .liveEvents
        rig.model.activity.selectedTab = .motion
        await rig.simulator.advance(by: .seconds(1))
        await rig.untilReleased(toAtMost: 0)
        #expect(rig.hubSubscribers == 0)
        #expect(rig.motionStreams == Self.motionStreamCount)
        rig.virtual.stopMotion()
    }

    @Test func aHundredCyclesThroughEveryTabLeaveNothingBehind() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        for cycle in 0..<100 {
            for tab in DashboardTab.allCases {
                await rig.show(tab)
                switch tab {
                case .liveEvents:
                    #expect(rig.hubSubscribers == 1 && rig.motionStreams == 0, "cycle \(cycle)")
                case .motion:
                    #expect(rig.hubSubscribers == 0 && rig.motionStreams == Self.motionStreamCount, "cycle \(cycle)")
                case .remote, .haptics, .screen:
                    #expect(rig.hubSubscribers == 0 && rig.motionStreams == 0, "cycle \(cycle)")
                }
            }
        }
        await rig.show(.remote)
        await rig.simulator.advance(by: .seconds(1))
        rig.expectIdle("after 100 cycles")
        #expect(rig.model.motion.isAccelerometerOn && rig.model.motion.isGyroscopeOn && rig.model.motion.isTurnsOn)
        rig.virtual.stopMotion()
    }

    // MARK: 4–5 Build-up and orphans

    @Test func subscriptionsNeverBuildUp() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        for _ in 0..<20 {
            await rig.show(.motion)
            await rig.show(.liveEvents)
        }
        await rig.show(.motion)
        #expect(rig.motionStreams == Self.motionStreamCount)
        #expect(rig.notifications == rig.idleNotifications + 2, "accelerometer and gyroscope, once each")
        #expect(rig.hubSubscribers == 0)
        // Each enable is matched by a disable: nothing is left on.
        let enabled = rig.central.notificationRequests.filter(\.enabled).count
        let disabled = rig.central.notificationRequests.filter { !$0.enabled }.count
        #expect(enabled - disabled == rig.notifications)
        await rig.show(.remote)
        rig.expectIdle()
        rig.virtual.stopMotion()
    }

    @Test func noTaskKeepsWorkingForAHiddenTab() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.motion)
        await rig.simulator.advance(by: .seconds(1))
        await rig.show(.liveEvents)
        rig.press(2)
        await rig.simulator.settle()
        await rig.show(.remote)

        let entries = rig.model.log.entries.count
        let total = rig.model.totalEvents
        rig.press(5)
        await rig.simulator.advance(by: .seconds(5))
        // Neither an event task nor a motion task did anything: no count, no reading, no figure, no log line.
        #expect(rig.model.totalEvents == total)
        #expect(rig.model.motion.accelerations.isEmpty && rig.model.motion.rotationRates.isEmpty)
        #expect(rig.model.motion.attitude == nil)
        #expect(rig.model.log.entries.count == entries)
        rig.expectIdle()
        rig.virtual.stopMotion()
    }

    // MARK: 6 State

    @Test func theUsersSettingsAndResultsSurviveEverySwitch() async throws {
        let rig = try await rig()
        let model = rig.model
        await rig.show(.liveEvents)
        rig.press(3)
        await rig.simulator.settle()
        await rig.until(model.totalEvents >= 6)
        model.tapMode = .immediate
        model.vibrationStrength = .strong
        model.vibrationDuration = 600
        model.convertsScreenDraft = true
        model.screenDraft = "Déjà"
        model.screenImageEditor.choose(ScreenImageExample.allCases[1])
        await model.screenImageEditor.waitForPreparation()
        let image = model.screenImageEditor.image
        await rig.motionSwitchesOn()
        model.motion.turnProfile = .strict
        let counts = model.counts

        for tab in DashboardTab.allCases + DashboardTab.allCases.reversed() { await rig.show(tab) }
        model.sceneChanged(to: .background)
        model.sceneChanged(to: .active)
        model.isCovered = true
        model.isCovered = false
        await rig.simulator.settle()

        #expect(model.counts == counts)
        #expect(model.totalEvents == 6)
        #expect(model.tapMode == .immediate)
        #expect(model.vibrationStrength == .strong && model.vibrationDuration == 600)
        #expect(model.convertsScreenDraft && model.screenDraft == "Déjà")
        #expect(model.screenImageEditor.image == image)
        #expect(model.motion.isAccelerometerOn && model.motion.isGyroscopeOn && model.motion.isTurnsOn)
        #expect(model.motion.turnProfile == .strict)
        rig.virtual.stopMotion()
    }

    // MARK: 7–10 Tabs

    @Test func liveEventsRecordsNothingOutsideItsTab() async throws {
        let rig = try await rig()
        await rig.show(.liveEvents)
        rig.press(6)
        await rig.simulator.settle()
        await rig.until(rig.model.totalEvents >= 12)
        #expect(rig.model.totalEvents == 12)
        #expect(rig.eventEntries == 12)

        await rig.show(.haptics)
        rig.press(3)
        await rig.simulator.advance(by: .seconds(1))
        await rig.show(.liveEvents)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.model.totalEvents == 12, "the 3 presses made on another tab are neither recorded nor replayed")
        #expect(rig.eventEntries == 12)
        #expect(rig.hubSubscribers == 1)
        rig.virtual.stopMotion()
    }

    @Test func aHiddenMotionTabProcessesNothing() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.motion)
        await rig.simulator.advance(by: .seconds(2))
        #expect(!rig.model.motion.accelerations.isEmpty)
        #expect(rig.model.motion.attitude != nil)

        await rig.show(.screen)
        let motionEntries = rig.motionEntries
        await rig.simulator.advance(by: .seconds(10))
        rig.expectIdle()
        #expect(rig.model.motion.accelerations.isEmpty && rig.model.motion.rotationRates.isEmpty)
        #expect(rig.model.motion.attitude == nil)
        #expect(rig.model.motion.acceleration == nil && rig.model.motion.rotationRate == nil)
        #expect(rig.motionEntries == motionEntries, "no orientation or turn logged while hidden")

        await rig.show(.motion)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.motionStreams == Self.motionStreamCount, "back at once, with no action from the user")
        #expect(!rig.model.motion.accelerations.isEmpty)
        rig.virtual.stopMotion()
    }

    @Test func aHiddenScreenTabSendsNothing() async throws {
        let rig = try await rig()
        await rig.show(.screen)
        rig.model.screenImageEditor.choose(ScreenImageExample.allCases[0])
        await rig.model.screenImageEditor.waitForPreparation()
        let writes = rig.writes
        await rig.show(.remote)
        await rig.simulator.advance(by: .seconds(10))
        #expect(rig.writes == writes)
        #expect(rig.virtual.screen.history.isEmpty)
        #expect(!rig.model.screenImageEditor.isPreparing)
        rig.virtual.stopMotion()
    }

    @Test func returningToScreenSendsNothing() async throws {
        let rig = try await rig()
        await rig.show(.screen)
        rig.model.liveScreenUpdates = true
        rig.model.screenDraft = "AB"
        await rig.simulator.advance(by: .seconds(1))
        let writes = rig.writes
        let shown = rig.virtual.screen.history.count
        #expect(shown >= 1)

        for tab in [DashboardTab.motion, .screen, .remote, .screen, .liveEvents, .screen] {
            await rig.show(tab)
            await rig.simulator.advance(by: .milliseconds(300))
        }
        rig.model.sceneChanged(to: .background)
        rig.model.sceneChanged(to: .active)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.writes == writes, "showing the tab again isn't a request to send")
        #expect(rig.virtual.screen.history.count == shown)
        #expect(rig.model.screenDraft == "AB" && rig.model.liveScreenUpdates)
        rig.virtual.stopMotion()
    }

    // MARK: 11 Haptics

    @Test func aVibrationEndingOnAnotherTabEndsNormally() async throws {
        let rig = try await rig()
        rig.virtual.playbackEnd = .afterDuration
        await rig.show(.haptics)
        rig.model.vibrationDuration = 400
        await rig.model.vibrate()
        #expect(rig.model.remote.haptics.current != nil)
        await rig.show(.remote)
        await rig.simulator.advance(by: .seconds(2))
        #expect(rig.model.remote.haptics.current == nil)
        #expect(rig.model.remote.haptics.lastPlayback?.end != nil)
        #expect(rig.model.log.entries.contains { $0.category == .haptics && $0.title.hasSuffix("ended") },
                "the end is logged even though Haptics is hidden")
        #expect(rig.model.hapticError == nil)
        await rig.show(.haptics)
        #expect(rig.model.remote.haptics.current == nil)
        rig.virtual.stopMotion()
    }

    // MARK: 12–13 Scene

    @Test func theBackgroundStopsTheShownTabsWorkAndKeepsAVirtualRemote() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.motion)
        rig.model.sceneChanged(to: .inactive)
        await rig.simulator.settle()
        #expect(rig.motionStreams == Self.motionStreamCount, "inactive still shows the dashboard")

        rig.model.sceneChanged(to: .background)
        await rig.simulator.advance(by: .seconds(5))
        rig.expectIdle()
        #expect(rig.model.remote.connectionState == .connected, "a virtual remote is never released")
        #expect(rig.model.activity.selectedTab == .motion)
        #expect(rig.model.motion.isAccelerometerOn)

        rig.model.sceneChanged(to: .inactive)
        rig.model.sceneChanged(to: .active)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.motionStreams == Self.motionStreamCount, "back in the foreground at once")
        rig.virtual.stopMotion()
    }

    @Test func theForegroundResumesOnlyTheShownTab() async throws {
        let rig = try await rig(isVirtual: false)
        await rig.motionSwitchesOn()
        await rig.show(.liveEvents)
        rig.model.sceneChanged(to: .background)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.model.remote.connectionState == .idle, "a physical remote is released in the background")
        rig.expectIdle()

        rig.model.sceneChanged(to: .active)
        await rig.simulator.advance(by: .seconds(2))
        #expect(rig.model.remote.connectionState == .connected)
        #expect(rig.hubSubscribers == 1)
        #expect(rig.motionStreams == 0, "Motion is hidden: the reconnection starts none of its sensors")
        #expect(!rig.sensorsStreaming)
        rig.press(1)
        await rig.simulator.settle()
        await rig.until(rig.model.totalEvents >= 2)
        #expect(rig.model.totalEvents == 2)
        rig.virtual.stopMotion()
    }

    // MARK: 14–15 Connection

    @Test func aDisconnectionWhileHiddenStartsNothing() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.remote)
        rig.model.disconnect()
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.model.remote.connectionState == .idle)
        #expect(rig.hubSubscribers == 0 && rig.motionStreams == 0)
        #expect(rig.model.motion.isAccelerometerOn, "the switches stay the user's")
        rig.virtual.stopMotion()
    }

    @Test func aReconnectionLeavesHiddenFeaturesOff() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.haptics)
        rig.model.disconnect()
        await rig.simulator.advance(by: .seconds(1))
        rig.model.connect()
        await rig.simulator.advance(by: .seconds(2))
        #expect(rig.model.remote.connectionState == .connected)
        rig.expectIdle("Haptics shown: the reconnection starts neither Live Events nor Motion")

        // A connection lost and recovered by itself on the Motion tab restarts the sensors there only.
        await rig.show(.motion)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.virtual.isStreamingAcceleration)
        rig.virtual.leaveRange()
        await rig.simulator.advance(by: .seconds(1))
        await rig.show(.screen)
        rig.virtual.returnToRange()
        await rig.simulator.advance(by: .seconds(10))
        #expect(rig.model.remote.connectionState == .connected)
        rig.expectIdle("reconnected while Screen is shown")
        rig.virtual.stopMotion()
    }

    // MARK: 16–17 Close and covering

    @Test func closingStopsEverythingForGoodAndReleasesTheModel() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.motion)
        rig.model.close()
        await rig.simulator.settle()
        rig.expectIdle()
        #expect(rig.model.activity.activeTab == nil)
        for tab in DashboardTab.allCases { await rig.show(tab) }
        rig.model.sceneChanged(to: .active)
        rig.model.isCovered = false
        await rig.simulator.advance(by: .seconds(1))
        rig.expectIdle("a closed dashboard never starts again")
        rig.virtual.stopMotion()

        // A model dropped by the app goes away with its tasks: nothing keeps it alive.
        weak var released: XRCDashboardModel?
        do {
            let model = XRCDashboardModel(remote: rig.model.remote, isVirtual: true, log: EventLog(capacity: 10))
            model.activity.selectedTab = .liveEvents
            await rig.simulator.settle()
            #expect(rig.hubSubscribers == 1)
            model.close()
            released = model
        }
        await rig.simulator.settle()
        #expect(released == nil)
        #expect(rig.hubSubscribers == 0)
    }

    @Test func aCoveringScreenPausesTheShownTabAndUncoveringResumesIt() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.motion)
        for _ in 0..<10 {
            rig.model.isCovered = true
            await rig.simulator.settle()
            rig.expectIdle("covered")
            #expect(rig.model.activity.selectedTab == .motion)
            #expect(rig.model.remote.connectionState == .connected)
            rig.model.isCovered = false
            await rig.simulator.settle()
            #expect(rig.motionStreams == Self.motionStreamCount, "uncovered")
        }
        await rig.show(.liveEvents)
        rig.model.isCovered = true
        await rig.simulator.settle()
        rig.press(2)
        await rig.simulator.settle()
        rig.model.isCovered = false
        await rig.simulator.settle()
        #expect(rig.model.totalEvents == 0, "events while covered are not recorded")
        #expect(rig.hubSubscribers == 1)
        rig.virtual.stopMotion()
    }

    // MARK: 18 Exclusive operation

    @Test func anExclusiveOperationNeverStartsTheSensorsThroughNavigation() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.remote)
        rig.model.exclusiveOperation = "Busy"
        await rig.show(.motion)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.motionStreams == 0, "nothing is turned on while the remote is reserved")
        #expect(!rig.sensorsStreaming)
        #expect(rig.model.motion.isAccelerometerOn, "the user's choice is kept")

        // Events aren't commands: Live Events still records during the operation.
        await rig.show(.liveEvents)
        rig.press(1)
        await rig.simulator.settle()
        await rig.until(rig.model.totalEvents >= 2)
        #expect(rig.model.totalEvents == 2)

        await rig.show(.motion)
        rig.model.exclusiveOperation = nil
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.motionStreams == Self.motionStreamCount, "what waited starts when the operation ends")
        #expect(rig.model.remote.connectionState == .connected)
        rig.virtual.stopMotion()
    }

    @Test func sensorsAlreadyOnStayOnDuringAnExclusiveOperationUntilTheTabIsLeft() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.motion)
        rig.model.exclusiveOperation = "Busy"
        await rig.simulator.settle()
        #expect(rig.motionStreams == Self.motionStreamCount)
        await rig.show(.remote)
        rig.expectIdle("leaving the tab stops them: stopping sends nothing the operation forbids")
        await rig.show(.motion)
        #expect(rig.motionStreams == 0, "but they don't start again during the operation")
        rig.model.exclusiveOperation = nil
        await rig.simulator.settle()
        #expect(rig.motionStreams == Self.motionStreamCount)
        rig.virtual.stopMotion()
    }

    // MARK: 19–20 Preferences and resume

    @Test func connectionPreferencesAreKept() async throws {
        let suite = "XRCKitUITests.lifecycle.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = XRCDashboardSettings(defaults: defaults, keyPrefix: "Test")
        settings.connectsAutomatically = false
        settings.releasesRemoteInBackground = false
        let rig = try await rig(isVirtual: false, settings: settings)
        for tab in DashboardTab.allCases { await rig.show(tab) }
        rig.model.sceneChanged(to: .background)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.model.remote.connectionState == .connected, "Release in Background off is respected")
        rig.model.sceneChanged(to: .active)
        rig.model.isCovered = true
        rig.model.isCovered = false
        #expect(!settings.connectsAutomatically && !settings.releasesRemoteInBackground)
        let reread = XRCDashboardSettings(defaults: defaults, keyPrefix: "Test")
        #expect(!reread.connectsAutomatically && !reread.releasesRemoteInBackground)
        rig.virtual.stopMotion()
    }

    @Test func resumingNeverSubscribesTwice() async throws {
        let rig = try await rig()
        await rig.motionSwitchesOn()
        await rig.show(.liveEvents)
        for _ in 0..<10 {
            rig.model.sceneChanged(to: .inactive)
            rig.model.sceneChanged(to: .background)
            rig.model.sceneChanged(to: .inactive)
            rig.model.sceneChanged(to: .active)
            rig.model.isCovered = true
            rig.model.isCovered = false
            rig.model.activity.selectedTab = .liveEvents
            rig.model.activityChanged()
        }
        await rig.simulator.settle()
        await rig.untilReleased(toAtMost: 1)
        #expect(rig.hubSubscribers == 1)
        var received = 0
        rig.model.onEvent = { _ in received += 1 }
        rig.press(1)
        await rig.simulator.settle()
        await rig.until(received >= 2)
        await rig.simulator.settle()
        #expect(received == 2, "each event once: press and release")
        #expect(rig.model.totalEvents == 2)

        await rig.show(.motion)
        for _ in 0..<10 {
            rig.model.sceneChanged(to: .background)
            rig.model.sceneChanged(to: .active)
            rig.model.activityChanged()
        }
        await rig.simulator.settle()
        #expect(rig.motionStreams == Self.motionStreamCount)
        #expect(rig.notifications == rig.idleNotifications + 2)
        rig.virtual.stopMotion()
    }
}
#endif
