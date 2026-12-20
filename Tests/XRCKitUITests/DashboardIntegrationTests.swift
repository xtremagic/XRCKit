#if os(iOS)
import Foundation
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// What an app builds on: one event stream shared with the app, its own log entries, the exclusive operation
/// lock, a model replacing another, virtual remotes recognized, and the nearby list in Core Bluetooth mode.
@MainActor
struct DashboardIntegrationTests {
    private func connected() async throws -> (XRCSimulator, XRCVirtualRemote, XRCDashboardModel) {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: true, log: EventLog(capacity: 50))
        await simulator.settle()
        return (simulator, virtual, model)
    }

    @Test func eachEventReachesTheAppOnceThroughTheModel() async throws {
        let (simulator, virtual, model) = try await connected()
        model.activity.selectedTab = .liveEvents
        var received: [XRCEvent.Kind] = []
        model.onEvent = { received.append($0.kind) }
        virtual.pressButton()
        virtual.releaseButton()
        virtual.setMagnet(true)
        await simulator.settle()
        #expect(received == [.buttonPressed, .buttonReleased, .magnetDetected])
        #expect(model.totalEvents == 3)
    }

    @Test func theAppAddsItsOwnLogEntries() {
        let model = XRCDashboardModel(log: EventLog(capacity: 10))
        model.addLogEntry("Tool opened", details: ["detail"])
        model.addLogEntry("Tool failed", isFailure: true)
        let last = model.log.entries.suffix(2)
        #expect(last.map(\.title) == ["Tool opened", "Tool failed"])
        #expect(last.map(\.category) == [.app, .failure])
        #expect(last.first?.details == ["detail"])
    }

    @Test func anExclusiveOperationRefusesConnectionChanges() async throws {
        let (simulator, _, model) = try await connected()
        model.exclusiveOperation = "An operation needs the remote."
        model.disconnect()
        model.forget()
        await model.chooseRemote()
        model.close()
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        #expect(model.remote.selection != nil)
        #expect(model.commandError == "An operation needs the remote.")
        #expect(model.log.entries.contains { $0.title == "Disconnect refused" })

        // Once the operation ends, the model that takes over commands the remote; the closed one never does.
        model.exclusiveOperation = nil
        let next = XRCDashboardModel(remote: model.remote, continuing: model)
        model.disconnect()
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        next.disconnect()
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
    }

    @Test func anExclusiveOperationRefusesEveryCommandThenEverythingIsAvailableAgain() async throws {
        let (simulator, virtual, model) = try await connected()
        model.activity.selectedTab = .motion   // the user is on the Motion tab
        model.exclusiveOperation = "Busy"
        #expect(!model.canShowText)
        #expect(!model.canShowImage)
        await model.vibrate()
        await model.play(XRCHapticPattern.predefined[0])
        await model.identify()
        model.screenDraft = "A"
        await model.showDraft()
        await model.clearScreen()
        model.screenImageEditor.choose(ScreenImageExample.allCases[0])
        await model.sendImage()
        model.motion.isAccelerometerOn = true
        model.motion.isGyroscopeOn = true
        model.motion.isTurnsOn = true
        await simulator.settle()
        #expect(virtual.playbacks.isEmpty)
        #expect(model.remote.screen.lastContent == nil)
        #expect(!model.motion.isAccelerometerOn && !model.motion.isGyroscopeOn && !model.motion.isTurnsOn)
        #expect(model.remote.motion.accelerometerState == .off)
        #expect(model.remote.motion.gyroscopeState == .off)
        #expect(!virtual.isStreamingAcceleration && !virtual.isStreamingRotation)
        #expect(model.hapticError == "Busy")
        let refused = model.log.entries.filter { $0.category == .failure }.map(\.title)
        #expect(refused.contains("Vibration refused"))
        #expect(refused.contains("Identify refused"))
        #expect(refused.contains("Text refused"))
        #expect(refused.contains("Clearing the screen refused"))
        #expect(refused.contains("Image refused"))
        #expect(refused.contains("Accelerometer refused"))
        #expect(refused.contains("Turns refused"))

        model.exclusiveOperation = nil
        #expect(model.canShowText)
        await model.vibrate()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        #expect(virtual.playbacks.count == 1)
        #expect(model.motion.isAccelerometerOn)
        #expect(model.remote.motion.accelerometerState == .on)
        model.motion.isAccelerometerOn = false
    }

    @Test func aSensorAlreadyOnStaysOnDuringAnExclusiveOperation() async throws {
        let (simulator, _, model) = try await connected()
        model.activity.selectedTab = .motion   // the user is on the Motion tab
        model.motion.isGyroscopeOn = true
        await simulator.settle()
        model.exclusiveOperation = "Busy"
        model.motion.turnProfile = .strict
        await simulator.settle()
        #expect(model.motion.isGyroscopeOn)
        #expect(model.remote.motion.gyroscopeState == .on)
        model.motion.isGyroscopeOn = false
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .off)
        model.exclusiveOperation = nil
    }

    @Test func closingEndsTurnsAndSensorsAndANewModelOfTheSameRemoteReconnects() async throws {
        let (simulator, _, model) = try await connected()
        model.activity.selectedTab = .motion   // the user is on the Motion tab
        model.motion.isTurnsOn = true
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .on)
        model.close()
        await simulator.settle()
        #expect(!model.motion.isTurnsOn)
        #expect(model.remote.motion.gyroscopeState == .off && model.remote.motion.accelerometerState == .off)
        #expect(model.remote.connectionState == .idle)

        let next = XRCDashboardModel(remote: model.remote, continuing: model)
        await simulator.settle()
        #expect(next.remote.connectionState == .connected)
        #expect(next.idleReason == nil)
    }

    @Test func anExclusiveOperationKeepsAReleasedRemoteReleasedWhenTheAppComesBack() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, log: EventLog(capacity: 50))
        model.sceneChanged(to: .background)
        await simulator.settle()
        #expect(remote.connectionState == .idle)
        model.exclusiveOperation = "Busy"
        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(remote.connectionState == .idle)
        model.exclusiveOperation = nil
        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(remote.connectionState == .connected)
    }

    @Test(.timeLimit(.minutes(1)))
    func identifyPlaybackEndsConnectionLossAndFirmwareAreLogged() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let model = XRCDashboardModel(remote: simulator.makeRemote(), isVirtual: true, log: EventLog(capacity: 50))
        try await simulator.connect(model.remote, to: virtual)
        await simulator.settle()
        #expect(model.log.entries.contains { $0.title == "Firmware 2.1.2" })
        // Identify waits for its vibration: the simulated clock moves meanwhile.
        try await simulator.run { await model.identify() }
        await simulator.settle()
        #expect(model.log.entries.contains { $0.title == "Identify accepted" })
        #expect(model.commandError == nil)
        virtual.finishPlayback()
        await simulator.settle()
        try await simulator.run { await model.vibrate() }
        virtual.finishPlayback()
        await simulator.settle()
        #expect(model.log.entries.contains { $0.title == "Vibration accepted" })
        #expect(model.log.entries.contains { $0.category == .haptics && $0.title.hasSuffix(" ended") })

        virtual.powerOff()
        await simulator.settle()
        let lost = try #require(model.log.entries.last { $0.category == .connection && $0.details.contains { $0.hasPrefix("reason: ") } })
        #expect(lost.title != "Connected")
    }

    @Test func anExclusiveOperationRefusesConnectOnAnIdleRemote() async throws {
        let (simulator, _, model) = try await connected()
        model.disconnect()
        await simulator.settle()
        model.exclusiveOperation = "Busy"
        model.connect()
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        #expect(model.log.entries.contains { $0.title == "Connect refused" })
        model.exclusiveOperation = nil
    }

    @Test func virtualRemotesAreRecognizedWithoutBeingTold() {
        // The public initializer, as apps call it.
        #expect(XRCDashboardModel(remote: XRCSimulator().makeRemote(), continuing: nil).isVirtual)
        #expect(!XRCDashboardModel(remote: XRCRemote(), continuing: nil).isVirtual)
    }

    @Test func theSettingsCarryTheAppsNote() {
        let defaults = UserDefaults(suiteName: "XRCKitUITests.\(UUID().uuidString)")!
        #expect(XRCDashboardSettings(defaults: defaults, keyPrefix: "T").note == nil)
        #expect(XRCDashboardSettings(defaults: defaults, keyPrefix: "T", note: "Only here.").note == "Only here.")
    }

    @Test func aPhysicalRemoteIsReleasedInTheBackgroundUnlessAnExclusiveOperationRuns() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        // Seen as a physical remote, as the dashboard of a Bluetooth app sees it.
        let model = XRCDashboardModel(remote: remote, log: EventLog(capacity: 50))
        model.exclusiveOperation = "Busy"
        model.sceneChanged(to: .background)
        await simulator.settle()
        #expect(remote.connectionState == .connected)
        #expect(model.log.entries.contains { $0.title == "Kept connected in the background" })
        // Ending the operation while still in the background releases the remote then.
        model.exclusiveOperation = nil
        await simulator.settle()
        #expect(remote.connectionState == .idle)
        #expect(model.idleReason == .pausedInBackground)
        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(remote.connectionState == .connected)
        model.sceneChanged(to: .background)
        await simulator.settle()
        #expect(remote.connectionState == .idle)
        #expect(model.idleReason == .pausedInBackground)
        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(remote.connectionState == .connected)
    }

    @Test(.timeLimit(.minutes(1)))
    func aClosedModelWritesNothingMoreAndLeavesTheRemoteToTheNextModel() async throws {
        let (simulator, virtual, model) = try await connected()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        model.close()
        let next = XRCDashboardModel(remote: model.remote, continuing: model)
        next.activity.selectedTab = .liveEvents
        await simulator.settle()
        #expect(next.remote.connectionState == .connected)
        let mark = model.log.entries.last?.id ?? -1

        // The closed model's views may still be on screen for a moment: nothing they do reaches the remote or the log.
        model.sceneChanged(to: .background)
        model.exclusiveOperation = "Busy"
        model.exclusiveOperation = nil
        model.close()
        model.tapMode = .immediate
        model.motion.isGyroscopeOn = true
        model.motion.isTurnsOn = true
        model.liveScreenUpdates = true
        model.screenDraft = "OLD"
        await model.vibrate()
        await model.identify()
        await simulator.settle()
        #expect(next.remote.connectionState == .connected)
        #expect(!model.motion.isGyroscopeOn && !model.motion.isTurnsOn)
        #expect(next.remote.motion.gyroscopeState == .off)
        #expect(virtual.playbacks.isEmpty)
        #expect(next.remote.screen.lastContent == nil)
        #expect(!model.log.entries.contains { $0.id > mark })

        // What happens on the remote is logged once, by the model that took over.
        try await simulator.run { await next.vibrate() }
        virtual.finishPlayback()
        virtual.pressButton()
        await simulator.settle()
        next.disconnect()
        await simulator.settle()
        let added = model.log.entries.filter { $0.id > mark }
        #expect(added.filter { $0.title == "Vibration accepted" }.count == 1)
        #expect(added.filter { $0.category == .haptics && $0.title.hasSuffix(" ended") }.count == 1)
        #expect(added.filter { $0.title == XRCEvent.Kind.buttonPressed.title }.count == 1)
        #expect(added.filter { $0.category == .connection && $0.title == XRCConnectionState.idle.title }.count == 1)
        #expect(model.totalEvents == 0 && next.totalEvents == 1)
        // The app's own entries are still accepted through the closed model (an app logs the switch there).
        model.addLogEntry("Switched")
        #expect(model.log.entries.last?.title == "Switched")
    }

    @Test func aNewModelContinuesTheLogOfTheOneItReplaces() {
        let first = XRCDashboardModel(remote: XRCSimulator().makeRemote())
        first.addLogEntry("Before")
        first.close()
        let second = XRCDashboardModel(remote: XRCSimulator().makeRemote(), continuing: first)
        #expect(second.log === first.log)
        #expect(second.log.entries.contains { $0.title == "Before" })
    }

    @Test func aNearbyRemoteIsChosenInCoreBluetoothMode() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(name: "XRC", firmware: .v2_1_2)
        var configuration = XRCConfiguration()
        configuration.selectionMode = .coreBluetooth
        let model = XRCDashboardModel(remote: simulator.makeRemote(configuration: configuration),
                                      log: EventLog(capacity: 50))
        // Buffers the newest list: read once the simulator has delivered the advertisements.
        var lists = model.remote.nearbyRemotes().makeAsyncIterator()
        await simulator.settle()
        let found = try #require(await lists.next()?.first)
        #expect(found.id == virtual.id)
        await model.choose(found)
        await simulator.settle()
        #expect(model.remote.selection?.id == virtual.id)
        #expect(model.remote.connectionState == .connected)
        #expect(model.log.entries.contains { $0.title == "Remote chosen" })
    }
}
#endif
