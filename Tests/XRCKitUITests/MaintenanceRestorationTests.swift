#if os(iOS)
import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// What the dashboard restores once an app's maintenance operation ends, on XRCKit's real engine
/// (`XRCSimulator`, manual clock) with a real maintenance session open under the lock, as an app does
/// during a maintenance operation: `exclusiveOperation` set first, then
/// `beginMaintenanceSession()`; the session ends (or is lost), then the lock is cleared.
///
/// Covers: commands and connection changes refused and logged under the lock, then allowed again; sensors
/// already on keep streaming; a stream that waited for the session resumes after it; a sensor the user turned
/// off is never turned back on; a disconnection during the session; the background and the foreground during
/// the lock; closing the dashboard during and after the lock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MaintenanceRestorationTests {
    static let operation = "Maintenance in progress: the remote is reserved until it ends."

    /// A dashboard on a connected virtual remote, the user on the Motion tab (where sensors run). `physical`:
    /// seen as a Core Bluetooth remote, so that it is released in the background like the app's real remote.
    private func connected(physical: Bool = false) async throws -> (XRCSimulator, XRCVirtualRemote, XRCDashboardModel) {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let model = XRCDashboardModel(remote: remote, isVirtual: !physical, log: EventLog(capacity: 500))
        model.activity.selectedTab = .motion
        await simulator.settle()
        try #require(remote.connectionState == .connected)
        return (simulator, virtual, model)
    }

    /// What the app does when an operation starts: the lock, then the session.
    private func beginOperation(on model: XRCDashboardModel) async throws -> XRCMaintenanceSession {
        model.exclusiveOperation = Self.operation
        let session = try await model.remote.beginMaintenanceSession()
        #expect(model.remote.isInMaintenance)
        return session
    }

    private func refusals(_ model: XRCDashboardModel) -> [String] {
        model.log.entries.filter { $0.category == .failure && $0.title.hasSuffix(" refused") }.map(\.title)
    }

    private func expectEverythingAvailable(_ model: XRCDashboardModel, _ virtual: XRCVirtualRemote,
                                           _ simulator: XRCSimulator,
                                           sourceLocation: SourceLocation = #_sourceLocation) async throws {
        #expect(model.exclusiveOperation == nil, sourceLocation: sourceLocation)
        #expect(model.motion.exclusiveOperation == nil, sourceLocation: sourceLocation)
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

    /// How the session of the operation ends, whatever the outcome of the operation itself (an update that
    /// succeeded or failed calls `end()`; a cancelled one too; an owner that goes away releases it; a remote
    /// restarting after a successful update loses the connection).
    enum SessionEnd: String, CaseIterable, CustomTestStringConvertible {
        case ended, released, remoteRestarted
        var testDescription: String { rawValue }
    }

    @Test(arguments: SessionEnd.allCases)
    func everyCommandIsAvailableAgainOnceTheOperationEnds(_ end: SessionEnd) async throws {
        let (simulator, virtual, model) = try await connected()
        var session: XRCMaintenanceSession? = try await beginOperation(on: model)
        await model.vibrate()
        await model.identify()
        model.screenDraft = "LOCKED"
        await model.showDraft()
        await simulator.settle()
        #expect(virtual.playbacks.isEmpty)
        #expect(virtual.screen.content == .blank)
        #expect(refusals(model) == ["Vibration refused", "Identify refused", "Text refused"])

        switch end {
        case .ended:
            session?.end()
        case .released:
            session = nil
        case .remoteRestarted:
            virtual.restart()
        }
        await simulator.settle()
        #expect(session?.isOpen != true)
        #expect(!model.remote.isInMaintenance)
        #expect(model.remote.connectionState == .connected)
        // Still locked until the app says the operation is over, even with the session gone.
        await model.vibrate()
        #expect(virtual.playbacks.isEmpty)
        #expect(refusals(model).last == "Vibration refused")

        model.exclusiveOperation = nil
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    // MARK: Sensors

    @Test func aSensorOnBeforeTheLockKeepsStreamingThroughItAndAfterIt() async throws {
        let (simulator, virtual, model) = try await connected()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        #expect(virtual.isStreamingAcceleration)

        let session = try await beginOperation(on: model)
        virtual.setAcceleration(XRCMotionVector(x: 0, y: 0, z: 1))
        await simulator.settle()
        #expect(model.motion.accelerations.count == 1, "readings keep arriving under the session")
        #expect(model.remote.motion.accelerometerState == .on)

        session.end()
        model.exclusiveOperation = nil
        await simulator.settle()
        #expect(model.motion.isAccelerometerOn)
        #expect(model.remote.motion.accelerometerState == .on)
        #expect(virtual.isStreamingAcceleration)
        virtual.setAcceleration(XRCMotionVector(x: 0, y: 1, z: 0))
        await simulator.settle()
        #expect(model.motion.accelerations.count == 2)
        #expect(!refusals(model).contains("Accelerometer refused"))
    }

    @Test func aStreamThatWaitedForTheSessionResumesWhenItEnds() async throws {
        let (simulator, virtual, model) = try await connected()
        // Turned on just before the operation: its subscription hasn't gone out when the session opens.
        model.motion.isAccelerometerOn = true
        let session = try await beginOperation(on: model)
        await simulator.settle()
        #expect(model.motion.isAccelerometerOn, "the switch stays on")
        #expect(model.remote.motion.accelerometerState == .waiting)
        #expect(!virtual.isStreamingAcceleration, "nothing new is turned on under the session")

        session.end()
        await simulator.settle()
        #expect(model.remote.motion.accelerometerState == .on)
        #expect(virtual.isStreamingAcceleration)
        model.exclusiveOperation = nil
        await simulator.settle()
        virtual.setAcceleration(XRCMotionVector(x: 1, y: 0, z: 0))
        await simulator.settle()
        #expect(model.motion.accelerations.count == 1)
    }

    @Test func aSensorTurnedOffDuringTheLockIsNotTurnedBackOn() async throws {
        let (simulator, virtual, model) = try await connected()
        model.motion.isAccelerometerOn = true
        model.motion.isGyroscopeOn = true
        await simulator.settle()
        let session = try await beginOperation(on: model)
        // Turning a sensor off is always allowed.
        model.motion.isGyroscopeOn = false
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .off)
        #expect(!virtual.isStreamingRotation)

        session.end()
        model.exclusiveOperation = nil
        await simulator.settle()
        #expect(!model.motion.isGyroscopeOn)
        #expect(model.remote.motion.gyroscopeState == .off)
        #expect(!virtual.isStreamingRotation)
        #expect(model.motion.isAccelerometerOn)
        #expect(model.remote.motion.accelerometerState == .on)
        #expect(!model.log.entries.contains { $0.title == "Gyroscope refused" })
    }

    @Test func aWaitingStreamTheUserTurnsOffIsNotStartedWhenTheSessionEnds() async throws {
        let (simulator, virtual, model) = try await connected()
        model.motion.isGyroscopeOn = true
        let session = try await beginOperation(on: model)
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .waiting)
        model.motion.isGyroscopeOn = false
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .off)

        session.end()
        model.exclusiveOperation = nil
        await simulator.settle()
        #expect(model.remote.motion.gyroscopeState == .off)
        #expect(!virtual.isStreamingRotation)
    }

    @Test func sensorsTheUserLeftOffStayOffAndCanBeTurnedOnAfterTheLock() async throws {
        let (simulator, virtual, model) = try await connected()
        let session = try await beginOperation(on: model)
        model.motion.isAccelerometerOn = true
        model.motion.isTurnsOn = true
        await simulator.settle()
        #expect(!model.motion.isAccelerometerOn && !model.motion.isTurnsOn)
        #expect(refusals(model).suffix(2) == ["Accelerometer refused", "Turns refused"])
        session.end()
        model.exclusiveOperation = nil
        await simulator.settle()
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

    @Test func aDisconnectionDuringTheSessionEndsItWhileTheLockHoldsUntilTheAppClearsIt() async throws {
        let (simulator, virtual, model) = try await connected()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        let session = try await beginOperation(on: model)

        virtual.powerOff()
        await simulator.settle()
        #expect(!session.isOpen)
        #expect(model.remote.connectionState != .connected)
        // The user can't change the connection while the app still runs its operation.
        model.disconnect()
        model.forget()
        await simulator.settle()
        #expect(model.remote.selection != nil)
        #expect(refusals(model).suffix(2) == ["Disconnect refused", "Forget refused"])

        // XRCKit reconnects on its own; the session never comes back.
        virtual.powerOn()
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        #expect(!session.isOpen && !model.remote.isInMaintenance)
        #expect(model.remote.motion.accelerometerState == .on, "the sensor that was on is subscribed again")
        #expect(virtual.isStreamingAcceleration)
        await model.vibrate()
        #expect(virtual.playbacks.isEmpty, "still locked")

        model.exclusiveOperation = nil
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    @Test func connectIsRefusedDuringTheLockAndAllowedAfterIt() async throws {
        let (simulator, virtual, model) = try await connected()
        let session = try await beginOperation(on: model)
        virtual.leaveRange()
        await simulator.advance(by: .seconds(6))
        #expect(!session.isOpen)
        model.connect()
        #expect(refusals(model).last == "Connect refused")
        model.exclusiveOperation = nil
        virtual.returnToRange()
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        model.disconnect()
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        model.connect()
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
    }

    // MARK: Background and foreground

    @Test func theBackgroundDuringTheOperationKeepsTheRemoteThenReleasesItAndTheForegroundRestoresSensors() async throws {
        let (simulator, virtual, model) = try await connected(physical: true)
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        let session = try await beginOperation(on: model)

        model.sceneChanged(to: .background)
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        #expect(session.isOpen, "the operation keeps its session in the background")
        #expect(model.log.entries.contains { $0.title == "Kept connected in the background" })
        #expect(model.idleReason == nil)

        // The operation ends while the app is still in the background: the remote is released then.
        session.end()
        model.exclusiveOperation = nil
        await simulator.settle()
        #expect(model.remote.connectionState == .idle)
        #expect(model.idleReason == .pausedInBackground)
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
        let (simulator, virtual, model) = try await connected(physical: true)
        let session = try await beginOperation(on: model)
        model.sceneChanged(to: .background)
        model.sceneChanged(to: .inactive)
        model.sceneChanged(to: .active)
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        #expect(session.isOpen)
        #expect(!model.log.entries.contains { $0.title == "Back in the foreground" })

        // Ended in the foreground: nothing is released or resumed.
        session.end()
        model.exclusiveOperation = nil
        await simulator.settle()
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
        let (simulator, virtual, model) = try await connected()
        let session = try await beginOperation(on: model)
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
        #expect(virtual.screen.history.isEmpty)
        #expect(model.remote.screen.lastContent == nil)
        #expect(model.remote.connectionState == .connected)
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
        // XRCKit itself refuses a command that bypasses the dashboard while the session is open.
        await #expect(throws: XRCError.busy) { try await model.remote.vibrate() }

        session.end()
        model.exclusiveOperation = nil
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    @Test func aTextWaitingForItsTurnWhenTheSessionOpensIsNotSentAfterIt() async throws {
        let (simulator, virtual, model) = try await connected()
        model.screenDraft = "FIRST"
        await model.showDraft()
        // XRCKit writes texts at least 200 ms apart: this one waits for its turn.
        model.screenDraft = "SECOND"
        let waiting = Task { await model.showDraft() }
        await simulator.settle()
        let session = try await beginOperation(on: model)
        try await simulator.run { await waiting.value }
        await simulator.advance(by: .seconds(1))
        #expect(virtual.screen.content == .text("FIRST"))
        let failed = try #require(model.log.entries.last { $0.title == "Text failed" })
        #expect(failed.details.last == XRCError.busy.description)

        session.end()
        model.exclusiveOperation = nil
        try await expectEverythingAvailable(model, virtual, simulator)
    }

    // MARK: Closing the dashboard

    @Test func closingTheDashboardDuringTheLockLeavesTheConnectionToTheOperation() async throws {
        let (simulator, virtual, model) = try await connected()
        model.motion.isAccelerometerOn = true
        await simulator.settle()
        let session = try await beginOperation(on: model)

        model.close()
        await simulator.settle()
        #expect(model.remote.connectionState == .connected)
        #expect(session.isOpen)
        #expect(!model.motion.isAccelerometerOn)
        #expect(!virtual.isStreamingAcceleration, "closing ends what the dashboard started")
        let events = model.totalEvents
        virtual.pressButton()
        await simulator.settle()
        #expect(model.totalEvents == events, "the closed dashboard's stream ended")

        session.end()
        model.exclusiveOperation = nil
        await simulator.settle()
        #expect(model.remote.connectionState == .connected, "nobody releases it once the operation ends")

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
        let (simulator, virtual, model) = try await connected()
        let session = try await beginOperation(on: model)
        session.end()
        model.exclusiveOperation = nil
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
        let (simulator, _, model) = try await connected()
        #expect(model.exclusiveOperation == nil && model.motion.exclusiveOperation == nil)
        #expect(model.canShowText && model.canShowImage)

        let session = try await beginOperation(on: model)
        #expect(model.motion.exclusiveOperation == Self.operation)
        #expect(!model.canShowText && !model.canShowImage)
        #expect(model.commandError == nil && model.hapticError == nil, "nothing is shown as an error before a refusal")
        await model.vibrate()
        await model.identify()
        #expect(model.hapticError == Self.operation)
        #expect(model.commandError == Self.operation)

        session.end()
        await simulator.settle()
        #expect(!model.canShowText, "locked until the app clears the operation")

        model.exclusiveOperation = nil
        #expect(model.motion.exclusiveOperation == nil)
        #expect(model.canShowText && model.canShowImage)
        // The last refusal stays shown until the next command, as any command error.
        #expect(model.commandError == Self.operation)
        await model.vibrate()
        #expect(model.hapticError == nil)
    }
}
#endif
