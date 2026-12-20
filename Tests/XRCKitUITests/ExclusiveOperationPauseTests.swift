#if os(iOS)
import Foundation
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The dashboard during an app's operation that takes the remote over through XRCKit's public API, on XRCKit's
/// real engine (`XRCSimulator`, manual clock): `exclusiveOperation` set first, then `remote.pause()`; the
/// operation's own connection to the remote; once that connection has ended, `remote.resume()`, then the
/// lock is cleared.
///
/// Covers: the remote is never connected twice (the dashboard's remote lets go before the operation connects,
/// and nothing of the dashboard reconnects it while the lock is set: Choose Remote, Connect, Disconnect,
/// Forget, the background and the foreground); commands and connection changes refused and logged under the
/// lock, then allowed again; sensors the user turned on are kept and stream again after `resume()`, a sensor
/// the user turned off is never turned back on; the remote restarting or lost during the operation; the
/// background and the foreground during the lock; closing the dashboard during and after the lock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ExclusiveOperationPauseTests {
    static let operation = "Maintenance in progress: the remote is reserved until it ends."

    /// An app's operation that needs the remote to itself, done as a separate component would: the lock and
    /// `pause()`, its own connection (here a second `XRCRemote` of the simulator, with its own remembered
    /// selection), then the end of that connection, `resume()` and the lock cleared.
    @MainActor
    final class Operation {
        let model: XRCDashboardModel
        let virtual: XRCVirtualRemote
        let simulator: XRCSimulator
        /// The operation's own connection, while it holds one.
        private(set) var link: XRCRemote?

        init(_ model: XRCDashboardModel, _ virtual: XRCVirtualRemote, _ simulator: XRCSimulator) {
            self.model = model
            self.virtual = virtual
            self.simulator = simulator
        }

        func begin(sourceLocation: SourceLocation = #_sourceLocation) async throws {
            model.exclusiveOperation = ExclusiveOperationPauseTests.operation
            model.remote.pause()
            await simulator.settle()
            #expect(model.remote.connectionState == .idle, sourceLocation: sourceLocation)
            #expect(virtual.connectionCount == 0, "the dashboard's remote let go first", sourceLocation: sourceLocation)
            var configuration = XRCConfiguration()
            configuration.selectionKey = "Operation"
            link = try await simulator.makeRemote(connectedTo: virtual, configuration: configuration)
            #expect(virtual.connectionCount == 1, sourceLocation: sourceLocation)
        }

        /// The operation's connection ends (done, failed, cancelled, or lost with the remote).
        func endLink() async {
            link?.pause()
            link = nil
            await simulator.settle()
        }

        /// What the app does once the operation's connection has ended: `resume()`, the dashboard's remote
        /// connected again, then the lock cleared.
        func end(sourceLocation: SourceLocation = #_sourceLocation) async {
            await endLink()
            #expect(virtual.connectionCount == 0, sourceLocation: sourceLocation)
            model.remote.resume()
            await settleUntilConnected()
            model.exclusiveOperation = nil
            await simulator.settle()
        }

        func settleUntilConnected() async {
            await simulator.settle()
            for _ in 0..<20 where model.remote.connectionState != .connected { await simulator.settle() }
        }
    }

    /// A dashboard on a connected virtual remote, the user on the Motion tab (where sensors run). `physical`:
    /// seen as a Core Bluetooth remote, so that it is released in the background like an app's real remote.
    private func connected(physical: Bool = false) async throws
        -> (XRCSimulator, XRCVirtualRemote, XRCDashboardModel, Operation) {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: !physical, log: EventLog(capacity: 500))
        model.activity.selectedTab = .motion
        await simulator.settle()
        try #require(remote.connectionState == .connected)
        return (simulator, virtual, model, Operation(model, virtual, simulator))
    }

    private func refusals(_ model: XRCDashboardModel) -> [String] {
        model.log.entries.filter { $0.category == .failure && $0.title.hasSuffix(" refused") }.map(\.title)
    }

    private func expectEverythingAvailable(_ model: XRCDashboardModel, _ virtual: XRCVirtualRemote,
                                           _ simulator: XRCSimulator,
                                           sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(model.exclusiveOperation == nil, sourceLocation: sourceLocation)
        #expect(model.motion.exclusiveOperation == nil, sourceLocation: sourceLocation)
        #expect(model.remote.connectionState == .connected, sourceLocation: sourceLocation)
        #expect(virtual.connectionCount == 1, "one connection: the dashboard's", sourceLocation: sourceLocation)
        #expect(model.canShowText && model.canShowImage, sourceLocation: sourceLocation)
        let playbacks = virtual.playbacks.count
        await model.vibrate()
        await simulator.settle()
        #expect(virtual.playbacks.count == playbacks + 1, "a vibration reaches the remote again", sourceLocation: sourceLocation)
        #expect(model.hapticError == nil, sourceLocation: sourceLocation)
        virtual.finishPlayback()
        await simulator.settle()
        model.screenDraft = "OK"
        await model.showDraft()
        await simulator.settle()
        #expect(virtual.screen.content == .text("OK"), sourceLocation: sourceLocation)
        #expect(model.commandError == nil, "the next command clears the lock's message", sourceLocation: sourceLocation)
        // Identify waits for its vibration: the simulated clock moves meanwhile.
        try await simulator.run { await model.identify() }
        #expect(model.log.entries.contains { $0.title == "Identify accepted" }, sourceLocation: sourceLocation)
    }

    // MARK: Outcomes

    /// How the operation's connection ends, whatever the outcome of the operation itself: the operation ends
    /// it (success, failure, cancellation), the remote restarts (as after a successful firmware update), or
    /// the remote is lost and comes back.
    enum LinkEnd: String, CaseIterable, CustomTestStringConvertible {
        case ended, remoteRestarted, remoteLost
        var testDescription: String { rawValue }
    }

    @Test(arguments: LinkEnd.allCases)
    func everyCommandIsAvailableAgainOnceTheOperationEnds(_ end: LinkEnd) async throws {
        let (simulator, virtual, model, operation) = try await connected()
        try await operation.begin()
        await model.vibrate()
        await model.identify()
        model.screenDraft = "LOCKED"
        await model.showDraft()
        await simulator.settle()
        #expect(virtual.playbacks.isEmpty)
        #expect(!virtual.screen.history.contains(.text("LOCKED")))
        #expect(refusals(model) == ["Vibration refused", "Identify refused", "Text refused"])

        switch end {
        case .ended:
            break
        case .remoteRestarted:
            virtual.restart()
        case .remoteLost:
            virtual.leaveRange()
            await simulator.settle()
            virtual.returnToRange()
        }
        await operation.endLink()
        #expect(model.remote.connectionState == .idle, "paused until the app resumes it")
        #expect(virtual.connectionCount == 0)
        model.remote.resume()
        await operation.settleUntilConnected()
        #expect(model.remote.connectionState == .connected)
        #expect(virtual.connectionCount == 1)
        // Still locked until the app says the operation is over, even with the remote connected again.
        await model.vibrate()
        #expect(virtual.playbacks.isEmpty)
        #expect(refusals(model).last == "Vibration refused")

        model.exclusiveOperation = nil
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    // MARK: Sensors

    @Test func aSensorOnBeforeTheLockIsKeptAndStreamsAgainAfterResume() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        #expect(virtual.isStreamingAcceleration)

        try await operation.begin()
        #expect(model.motion.isAccelerometerOn, "the switch stays on")
        #expect(model.remote.motion.accelerometerState == .waiting)
        #expect(!virtual.isStreamingAcceleration, "the operation's connection streams nothing")
        virtual.setAcceleration(XRCMotionVector(x: 0, y: 0, z: 1))
        await simulator.settle()
        #expect(model.motion.accelerations.isEmpty)

        await operation.end()
        #expect(model.motion.isAccelerometerOn)
        #expect(model.remote.motion.accelerometerState == .on)
        #expect(virtual.isStreamingAcceleration)
        virtual.setAcceleration(XRCMotionVector(x: 0, y: 1, z: 0))
        await simulator.settle()
        #expect(model.motion.accelerations.count == 1)
        #expect(!refusals(model).contains("Accelerometer refused"))
    }

    @Test func aSensorTurnedOnJustBeforeTheLockWaitsAndStartsAfterResume() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        // Turned on just before the operation: its subscription hasn't gone out when the remote is paused.
        model.motion.isAccelerometerOn = true
        try await operation.begin()
        await simulator.settle()
        #expect(model.motion.isAccelerometerOn, "the switch stays on")
        #expect(model.remote.motion.accelerometerState == .waiting)
        #expect(!virtual.isStreamingAcceleration)

        await operation.end()
        #expect(model.remote.motion.accelerometerState == .on)
        #expect(virtual.isStreamingAcceleration)
        virtual.setAcceleration(XRCMotionVector(x: 1, y: 0, z: 0))
        await simulator.settle()
        #expect(model.motion.accelerations.count == 1)
    }

    @Test func aSensorTurnedOffDuringTheLockIsNotTurnedBackOn() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        model.motion.isAccelerometerOn = true
        model.motion.isGyroscopeOn = true
        await simulator.settle()
        try await operation.begin()
        // Turning a sensor off is always allowed.
        model.motion.isGyroscopeOn = false
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .off)

        await operation.end()
        #expect(!model.motion.isGyroscopeOn)
        #expect(model.remote.motion.gyroscopeState == .off)
        #expect(!virtual.isStreamingRotation)
        #expect(model.motion.isAccelerometerOn)
        #expect(model.remote.motion.accelerometerState == .on)
        #expect(virtual.isStreamingAcceleration)
        #expect(!model.log.entries.contains { $0.title == "Gyroscope refused" })
    }

    @Test func aWaitingStreamTheUserTurnsOffIsNotStartedAfterResume() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        model.motion.isGyroscopeOn = true
        try await operation.begin()
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .waiting)
        model.motion.isGyroscopeOn = false
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .off)

        await operation.end()
        #expect(model.remote.motion.gyroscopeState == .off)
        #expect(!virtual.isStreamingRotation)
    }

    @Test func sensorsTheUserLeftOffStayOffAndCanBeTurnedOnAfterTheLock() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        try await operation.begin()
        model.motion.isAccelerometerOn = true
        model.motion.isTurnsOn = true
        await simulator.settle()
        #expect(!model.motion.isAccelerometerOn && !model.motion.isTurnsOn)
        #expect(refusals(model).suffix(2) == ["Accelerometer refused", "Turns refused"])
        await operation.end()
        #expect(model.remote.motion.accelerometerState == .off && model.remote.motion.gyroscopeState == .off)
        #expect(!virtual.isStreamingAcceleration && !virtual.isStreamingRotation)

        model.motion.isTurnsOn = true
        await simulator.settle()
        #expect(model.motion.isTurnsOn)
        #expect(virtual.isStreamingAcceleration && virtual.isStreamingRotation)
        model.motion.isTurnsOn = false
        await simulator.settle()
    }

    // MARK: Connection

    @Test func noDashboardPathReconnectsTheRemoteDuringTheLock() async throws {
        let (simulator, virtual, model, operation) = try await connected(physical: true)
        let selection = model.remote.selection
        try await operation.begin()

        model.connect()
        await model.chooseRemote()
        await model.choose(virtual.nearbyRemote)
        model.disconnect()
        model.forget()
        model.sceneChanged(to: .background)
        model.sceneChanged(to: .inactive)
        model.sceneChanged(to: .active)
        model.becameActive()
        await simulator.advance(by: .seconds(10))
        #expect(model.remote.connectionState == .idle)
        #expect(model.remote.selection == selection)
        #expect(virtual.connectionCount == 1, "only the operation's connection")
        #expect(refusals(model) == ["Connect refused", "Choosing a remote refused", "Choosing a remote refused",
                                    "Disconnect refused", "Forget refused"])
        #expect(!model.log.entries.contains { $0.title == "Back in the foreground" })
        #expect(!model.log.entries.contains { $0.title == "Released while in the background" })
        #expect(model.idleReason == nil)

        await operation.end()
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    @Test func aRemoteLostDuringTheOperationIsReconnectedOnlyAfterResume() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        try await operation.begin()

        virtual.powerOff()
        await operation.endLink()
        #expect(virtual.connectionCount == 0)
        // The user can't change the connection while the app still runs its operation.
        model.disconnect()
        model.forget()
        await simulator.settle()
        #expect(model.remote.selection != nil)
        #expect(refusals(model).suffix(2) == ["Disconnect refused", "Forget refused"])

        // The remote comes back: the paused remote doesn't reconnect on its own.
        virtual.powerOn()
        await simulator.advance(by: .seconds(10))
        #expect(model.remote.connectionState == .idle)
        #expect(!virtual.isConnected)

        model.remote.resume()
        await operation.settleUntilConnected()
        #expect(model.remote.connectionState == .connected)
        #expect(model.remote.motion.accelerometerState == .on, "the sensor that was on is subscribed again")
        #expect(virtual.isStreamingAcceleration)
        await model.vibrate()
        #expect(virtual.playbacks.isEmpty, "still locked")

        model.exclusiveOperation = nil
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    @Test func connectIsRefusedDuringTheLockAndAllowedAfterIt() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        try await operation.begin()
        model.connect()
        #expect(refusals(model).last == "Connect refused")
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        await operation.end()
        #expect(model.remote.connectionState == .connected)
        model.disconnect()
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        #expect(!virtual.isConnected)
        model.connect()
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
    }

    // MARK: Background and foreground

    @Test func theBackgroundDuringTheOperationLeavesTheRemoteToItThenReleasesItAndTheForegroundRestoresSensors() async throws {
        let (simulator, virtual, model, operation) = try await connected(physical: true)
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        try await operation.begin()

        model.sceneChanged(to: .background)
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        #expect(operation.link?.connectionState == .connected, "the operation keeps its connection in the background")
        #expect(virtual.connectionCount == 1)
        #expect(model.idleReason == nil)
        #expect(!model.log.entries.contains { $0.title == "Released while in the background" })

        // The operation ends while the app is still in the background: the remote is released then.
        await operation.end()
        #expect(model.remote.connectionState == .idle)
        #expect(model.idleReason == .pausedInBackground)
        #expect(model.log.entries.contains { $0.title == "Released while in the background" })
        #expect(!virtual.isConnected)
        #expect(model.motion.isAccelerometerOn, "the switch is kept for the return")

        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        #expect(model.idleReason == nil)
        #expect(model.remote.motion.accelerometerState == .on)
        #expect(virtual.isStreamingAcceleration)
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    @Test func comingBackDuringTheOperationLeavesTheConnectionToIt() async throws {
        let (simulator, virtual, model, operation) = try await connected(physical: true)
        try await operation.begin()
        model.sceneChanged(to: .background)
        model.sceneChanged(to: .inactive)
        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        #expect(virtual.connectionCount == 1)
        #expect(!model.log.entries.contains { $0.title == "Back in the foreground" })

        // Ended in the foreground: the dashboard neither releases nor resumes anything itself.
        await operation.end()
        #expect(model.remote.connectionState == .connected)
        #expect(model.idleReason == nil)
        #expect(!model.log.entries.contains { $0.title == "Released while in the background" })
        try await expectEverythingAvailable(model, virtual, simulator)

        // The next background releases the remote again, as before the operation.
        model.sceneChanged(to: .background)
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
    }

    // MARK: Concurrent commands

    @Test func commandsSentTogetherDuringTheLockAreAllRefusedAndLogged() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        try await operation.begin()
        model.screenDraft = "A"
        model.screenImageEditor.choose(ScreenImageExample.allCases[0])
        let effect = try #require(XRCHapticEffect.all.first)
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await model.vibrate() }
            group.addTask { await model.play(effect) }
            group.addTask { await model.play(XRCHapticPattern.predefined[0]) }
            group.addTask { await model.identify() }
            group.addTask { await model.showDraft() }
            group.addTask { await model.clearScreen() }
            group.addTask { await model.sendImage() }
            group.addTask { await model.chooseRemote() }
            group.addTask { @MainActor in model.disconnect() }
        }
        await simulator.settle()
        #expect(virtual.playbacks.isEmpty)
        // Firmware 2.1.x clears its screen when the app disconnects: nothing else was drawn.
        #expect(virtual.screen.history == [.blank])
        #expect(model.remote.screen.lastContent == nil)
        #expect(model.remote.connectionState == .idle)
        #expect(virtual.connectionCount == 1)
        let refused = model.log.entries.filter { $0.title.hasSuffix(" refused") }
        #expect(Set(refused.map(\.title)) == [
            "Vibration refused", "Effect refused", "\(XRCHapticPattern.predefined[0].name ?? "Pattern") refused",
            "Identify refused", "Text refused", "Clearing the screen refused", "Image refused",
            "Choosing a remote refused", "Disconnect refused",
        ])
        #expect(refused.count == 9)
        #expect(refused.allSatisfy { $0.category == .failure && $0.details == [Self.operation] })
        #expect(model.commandError == Self.operation)
        #expect(model.hapticError == Self.operation)
        // XRCKit itself sends nothing for a command that bypasses the dashboard: the remote is paused.
        await #expect(throws: XRCError.notConnected) { try await model.remote.vibrate() }
        #expect(virtual.playbacks.isEmpty)

        await operation.end()
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    @Test func aTextWaitingForItsTurnWhenTheOperationBeginsIsNotSentAfterIt() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        model.screenDraft = "FIRST"
        await model.showDraft()
        // XRCKit writes texts at least 200 ms apart: this one waits for its turn.
        model.screenDraft = "SECOND"
        let waiting = Task { await model.showDraft() }
        await simulator.settle()
        try await operation.begin()
        try await simulator.run { await waiting.value }
        let failed = try #require(model.log.entries.last { $0.title == "Text failed" })
        #expect(failed.details.last == XRCError.notConnected.description)

        await operation.end()
        await simulator.advance(by: .seconds(1))
        #expect(virtual.screen.history.contains(.text("FIRST")))
        #expect(!virtual.screen.history.contains(.text("SECOND")))
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    // MARK: Closing the dashboard

    @Test func closingTheDashboardDuringTheLockLeavesTheConnectionToTheOperation() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        try await operation.begin()

        model.close()
        await simulator.settle()
        #expect(model.remote.connectionState == .idle, "closing doesn't resume the remote")
        #expect(virtual.connectionCount == 1)
        #expect(!model.motion.isAccelerometerOn)
        #expect(model.remote.motion.accelerometerState == .off, "closing ends what the dashboard started")

        await operation.end()
        #expect(model.remote.connectionState == .connected, "nobody releases it once the operation ends")
        #expect(!virtual.isStreamingAcceleration)
        let events = model.totalEvents
        virtual.pressButton()
        await simulator.settle()
        #expect(model.totalEvents == events, "the closed dashboard's stream ended")

        // The next dashboard of the same remote takes it over and commands it.
        let next = XRCDashboardModel(remote: model.remote, continuing: model)
        await simulator.settle()
        #expect(next.remote.connectionState == .connected)
        #expect(next.log === model.log)
        #expect(!next.motion.isAccelerometerOn)
        #expect(next.remote.motion.accelerometerState == .off)
        try await expectEverythingAvailable(next, virtual, simulator)
    }

    @Test func closingTheDashboardAfterTheLockPausesTheRemoteAsUsual() async throws {
        let (simulator, virtual, model, operation) = try await connected()
        try await operation.begin()
        await operation.end()
        model.close()
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        #expect(!virtual.isConnected)
        let next = XRCDashboardModel(remote: model.remote, continuing: model)
        await simulator.settle()
        #expect(next.remote.connectionState == .connected)
    }

    // MARK: What the views show

    /// The views' lock messages come from these properties: the connection footer and the unavailable reasons
    /// of the Remote, Haptics and Screen tabs read `exclusiveOperation`, the Motion tab reads the monitor's,
    /// the send buttons `canShowText` / `canShowImage`, and the error lines `commandError` / `hapticError`.
    @Test func theLockTheViewsShowFollowsTheOperation() async throws {
        let (simulator, _, model, operation) = try await connected()
        #expect(model.exclusiveOperation == nil && model.motion.exclusiveOperation == nil)
        #expect(model.canShowText && model.canShowImage)

        try await operation.begin()
        #expect(model.motion.exclusiveOperation == Self.operation)
        #expect(!model.canShowText && !model.canShowImage)
        #expect(model.commandError == nil && model.hapticError == nil, "nothing is shown as an error before a refusal")
        await model.vibrate()
        await model.identify()
        #expect(model.hapticError == Self.operation)
        #expect(model.commandError == Self.operation)

        await operation.endLink()
        model.remote.resume()
        await operation.settleUntilConnected()
        #expect(model.remote.connectionState == .connected)
        #expect(!model.canShowText, "locked until the app clears the operation")

        model.exclusiveOperation = nil
        #expect(model.motion.exclusiveOperation == nil)
        #expect(model.canShowText && model.canShowImage)
        // The last refusal stays shown until the next command, as any command error.
        #expect(model.commandError == Self.operation)
        await model.vibrate()
        await simulator.settle()
        #expect(model.hapticError == nil)
    }
}
#endif
