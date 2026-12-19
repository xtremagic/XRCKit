#if os(iOS)
import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting
@testable import XRCKitUI

/// Rotation Lab within the dashboard's life cycle: whatever the order of tab switches, page pushes and pops,
/// scene phases, covers, disconnections and exclusive operations, only one consumer of the sensors works at a
/// time (the lab or the rest of Motion), nothing builds up or is left running, Motion comes back exactly as the
/// user left it, and the lab's results stay. Counted on XRCKit's own resources (motion streams, event
/// subscribers, Bluetooth notifications and writes of the simulated central), on XRCKitTesting's manual clock.
/// Complements `RotationLabModelTests` (the lab's own behaviour and measurements).
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct RotationLabLifecycleTests {
    @MainActor struct Rig {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let model: XRCDashboardModel
        let central: SimulatedCentral
        /// Bluetooth notifications on while the dashboard does nothing (Event, Update Status…).
        let idleNotifications: Int

        var monitor: MotionMonitor { model.motion }
        var lab: RotationLabModel { model.motion.rotationLab }
        var streams: Int { model.remote.motion.streamCount }
        var hubSubscribers: Int { model.remote.hub.subscriberCount }
        var notifications: Int { central.notifying.values.map(\.count).reduce(0, +) }
        var writes: Int { central.writes.count }
        var sensors: (acceleration: Bool, rotation: Bool) { (virtual.isStreamingAcceleration, virtual.isStreamingRotation) }
        var switches: [Bool] { [monitor.isAccelerometerOn, monitor.isGyroscopeOn, monitor.isTurnsOn] }
        var running: [Bool] { [monitor.isAccelerometerRunning, monitor.isGyroscopeRunning, monitor.isTurnsRunning] }

        func show(_ tab: DashboardTab) async {
            model.activity.selectedTab = tab
            await simulator.settle()
        }

        func setLab(shown: Bool) async {
            lab.isShown = shown
            await simulator.settle()
        }

        func setSwitches(_ values: [Bool]) async {
            monitor.isAccelerometerOn = values[0]
            monitor.isGyroscopeOn = values[1]
            monitor.isTurnsOn = values[2]
            await simulator.settle()
        }

        func entries(prefix: String) -> Int { model.log.entries.count { $0.title.hasPrefix(prefix) } }

        /// Waits until XRCKit has released the event streams the dashboard stopped (see
        /// `DashboardLifecycleTests.Rig.untilReleased(toAtMost:)`): a stream stopped before its task ran is
        /// released on the concurrent executor, which `settle()` doesn't wait for. Bounded.
        func untilReleased(toAtMost count: Int) async {
            let deadline = ContinuousClock.now + .seconds(10)
            while hubSubscribers > count, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }

        /// Nothing of the dashboard's own runs.
        func expectIdle(_ comment: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(streams == 0, comment, sourceLocation: sourceLocation)
            #expect(hubSubscribers == 0, comment, sourceLocation: sourceLocation)
            #expect(notifications <= idleNotifications, comment, sourceLocation: sourceLocation)
            #expect(!lab.isRunning && !monitor.isAccelerometerRunning && !monitor.isGyroscopeRunning
                    && !monitor.isTurnsRunning, comment, sourceLocation: sourceLocation)
            #expect(!sensors.acceleration && !sensors.rotation, comment, sourceLocation: sourceLocation)
        }
    }

    /// The lab's streams: accelerometer readings and gyroscope readings.
    static let labStreams = 2
    /// Motion's four streams with every switch on.
    static let motionStreams = 4

    private func rig(isVirtual: Bool = true,
                     motion: XRCMotionScenario = .flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 1))
        async throws -> Rig {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let central = try #require(remote.backend.central as? SimulatedCentral)
        await simulator.settle()
        let idle = central.notifying.values.map(\.count).reduce(0, +)
        let model = XRCDashboardModel(remote: remote, isVirtual: isVirtual, log: EventLog(capacity: 10_000))
        await simulator.settle()
        virtual.startMotion(motion)
        return Rig(simulator: simulator, virtual: virtual, model: model, central: central, idleNotifications: idle)
    }

    /// Flat for 1.5 s (the gyroscope's offset is measured), then a turn around the vertical, then flat.
    /// Positive `degreesPerSecond` is counterclockwise seen from above.
    private static func turn(degreesPerSecond: Double, for duration: Duration) -> XRCMotionScenario {
        XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: degreesPerSecond, for: duration))
            .then(.flat())
            .noise(acceleration: 0.004, rotationRate: 0.3, seed: 3)
    }

    // MARK: Opening from Motion, going back

    /// Every combination of Motion's three switches: opening the lab and going back leaves the switches, the
    /// running sensors, XRCKit's streams and the remote's sensors exactly as they were. A gyroscope off before
    /// stays off after, even though the lab used it meanwhile.
    @Test func goingBackRestoresMotionExactlyForEverySwitchCombination() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        for combination in 0..<8 {
            let values = [combination & 1 != 0, combination & 2 != 0, combination & 4 != 0]
            await rig.setSwitches(values)
            await rig.simulator.advance(by: .milliseconds(200))
            let before = (switches: rig.switches, running: rig.running, streams: rig.streams, sensors: rig.sensors,
                          notifications: rig.notifications)

            await rig.setLab(shown: true)
            #expect(rig.lab.isRunning && !rig.monitor.isActive, "\(values)")
            #expect(rig.streams == Self.labStreams, "\(values): the lab is the one consumer")
            #expect(rig.sensors.acceleration && rig.sensors.rotation, "\(values)")
            #expect(rig.notifications == rig.idleNotifications + 2, "\(values): accelerometer and gyroscope, once each")
            #expect(rig.switches == values, "\(values): the lab never touches Motion's switches")
            #expect(rig.monitor.attitude == nil && rig.monitor.accelerations.isEmpty && rig.monitor.turns.isEmpty,
                    "\(values): Motion's estimator, charts and turns are suspended")
            await rig.simulator.advance(by: .milliseconds(300))

            await rig.setLab(shown: false)
            await rig.simulator.advance(by: .milliseconds(200))
            #expect(!rig.lab.isRunning && rig.monitor.isActive, "\(values)")
            #expect(rig.switches == before.switches, "\(values)")
            #expect(rig.running == before.running, "\(values)")
            #expect(rig.streams == before.streams, "\(values)")
            #expect(rig.sensors == before.sensors, "\(values): a sensor off before is off again")
            #expect(rig.notifications == before.notifications, "\(values)")
        }
        rig.virtual.stopMotion()
    }

    /// The page stays pushed while another tab is shown: the lab is then inactive, Motion too. Back on Motion,
    /// the lab (not the rest of Motion) resumes; popping it then brings Motion back.
    @Test func thePushedPageOutlivesTabSwitchesAndOnlyItResumes() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.setSwitches([true, true, true])
        await rig.setLab(shown: true)
        for tab in [DashboardTab.remote, .liveEvents, .haptics, .screen] {
            await rig.show(tab)
            #expect(rig.lab.isShown && !rig.lab.isRunning && !rig.monitor.isActive, "\(tab)")
            #expect(rig.streams == 0, "\(tab)")
            #expect(rig.hubSubscribers == (tab == .liveEvents ? 1 : 0), "\(tab)")
            await rig.show(.motion)
            #expect(rig.lab.isRunning && !rig.monitor.isActive, "back from \(tab)")
            #expect(rig.streams == Self.labStreams && rig.hubSubscribers == 0, "back from \(tab)")
        }
        await rig.setLab(shown: false)
        #expect(rig.monitor.isActive && rig.streams == Self.motionStreams)
        rig.virtual.stopMotion()
    }

    // MARK: Connection

    /// A connection lost in the middle of a turn and recovered: the lab keeps its two streams (no second
    /// subscription), the turn under way is dropped, the reference starts again, the earlier result stays, and
    /// the next turn is measured normally.
    @Test func aDisconnectionDuringAMeasurementAndTheReconnection() async throws {
        let rig = try await rig(motion: Self.turn(degreesPerSecond: -90, for: .seconds(1)))
        await rig.show(.motion)
        await rig.setLab(shown: true)
        await rig.simulator.advance(by: .seconds(4))
        #expect(rig.lab.results.count == 1, "a clockwise quarter turn")
        let first = try #require(rig.lab.results.first)
        #expect(first.direction == .clockwise)

        // A second turn, interrupted half-way.
        rig.virtual.startMotion(Self.turn(degreesPerSecond: 90, for: .seconds(2)))
        await rig.simulator.advance(by: .milliseconds(2300))
        #expect(rig.lab.current != nil, "a turn is under way")
        let epoch = rig.lab.referenceEpoch
        rig.virtual.leaveRange()
        await rig.simulator.advance(by: .seconds(3))
        #expect(rig.lab.unavailableReason == "Not connected")
        #expect(rig.lab.isRunning && rig.streams == Self.labStreams, "the streams wait across the disconnection")

        rig.virtual.startMotion(.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 5))
        rig.virtual.returnToRange()
        await rig.simulator.advance(by: .seconds(10))
        #expect(rig.model.remote.connectionState == .connected)
        #expect(rig.lab.unavailableReason == nil)
        #expect(rig.streams == Self.labStreams, "no second subscription after the reconnection")
        #expect(rig.notifications == rig.idleNotifications + 2)
        #expect(rig.lab.referenceEpoch > epoch, "the reference starts again after the interruption")
        #expect(rig.lab.current == nil, "the interrupted turn is dropped")
        #expect(rig.lab.results.count == 1 && rig.lab.results.first == first, "the earlier result stays")
        #expect(rig.lab.calibration == .ready)

        rig.virtual.startMotion(Self.turn(degreesPerSecond: 90, for: .seconds(1)))
        await rig.simulator.advance(by: .seconds(4))
        #expect(rig.lab.results.count == 2)
        #expect(rig.lab.results.first?.direction == .counterclockwise)
        #expect(rig.lab.counts == .init(clockwise: 1, counterclockwise: 1))
        rig.virtual.stopMotion()
    }

    /// A user's disconnection while the lab is shown, then Connect: the same, without a lost connection.
    @Test func disconnectAndConnectWhileTheLabIsShown() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.setLab(shown: true)
        await rig.simulator.advance(by: .seconds(2))
        #expect(rig.lab.calibration == .ready)
        rig.model.disconnect()
        await rig.simulator.advance(by: .seconds(3))
        #expect(rig.model.remote.connectionState == .idle)
        #expect(rig.lab.unavailableReason == "Not connected")
        #expect(rig.streams == Self.labStreams)
        rig.model.connect()
        await rig.simulator.advance(by: .seconds(3))
        #expect(rig.model.remote.connectionState == .connected)
        #expect(rig.streams == Self.labStreams && rig.notifications == rig.idleNotifications + 2)
        #expect(rig.lab.calibration == .ready, "measured again after the gap")
        await rig.setLab(shown: false)
        await rig.show(.remote)
        rig.expectIdle()
        rig.virtual.stopMotion()
    }

    // MARK: Scene

    /// A physical remote is released in the background and reconnected in the foreground: the lab stops and
    /// resumes from a new reference, with one subscription per sensor.
    @Test func theBackgroundReleasesAPhysicalRemoteAndTheLabResumes() async throws {
        let rig = try await rig(isVirtual: false)
        await rig.show(.motion)
        await rig.setLab(shown: true)
        await rig.simulator.advance(by: .seconds(1))
        let epoch = rig.lab.referenceEpoch

        rig.model.sceneChanged(to: .inactive)
        await rig.simulator.settle()
        #expect(rig.lab.isRunning, "inactive still shows the page")
        rig.model.sceneChanged(to: .background)
        await rig.simulator.advance(by: .seconds(2))
        #expect(rig.model.remote.connectionState == .idle)
        #expect(rig.lab.isShown)
        rig.expectIdle("in the background")

        rig.model.sceneChanged(to: .active)
        await rig.simulator.advance(by: .seconds(3))
        #expect(rig.model.remote.connectionState == .connected)
        #expect(rig.lab.isRunning && !rig.monitor.isActive)
        #expect(rig.streams == Self.labStreams && rig.notifications == rig.idleNotifications + 2)
        #expect(rig.lab.referenceEpoch > epoch)
        rig.virtual.stopMotion()
    }

    // MARK: Navigation

    /// 600 changes in a seeded random order — tab, page pushed or popped, scene phase, cover — with no
    /// settling between them, checked every 50 changes: the state is always the one the last flags call for.
    @Test func rapidNavigationAlwaysEndsInTheStateTheFlagsCallFor() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.setSwitches([true, true, true])
        var random = SeededRandom(seed: 42)
        var isForeground = true
        var isCovered = false
        for step in 1...600 {
            switch random.next(5) {
            case 0: rig.model.activity.selectedTab = DashboardTab.allCases[random.next(DashboardTab.allCases.count)]
            case 1: rig.lab.isShown.toggle()
            case 2:
                isForeground.toggle()
                rig.model.sceneChanged(to: isForeground ? .active : .background)
            case 3:
                isCovered.toggle()
                rig.model.isCovered = isCovered
            default: rig.model.activity.selectedTab = .motion
            }
            guard step % 50 == 0 else { continue }
            await rig.simulator.advance(by: .milliseconds(100))
            let tab = rig.model.activity.selectedTab
            let active = isForeground && !isCovered
            let labRuns = active && tab == .motion && rig.lab.isShown
            let motionRuns = active && tab == .motion && !rig.lab.isShown
            let events = active && tab == .liveEvents ? 1 : 0
            await rig.untilReleased(toAtMost: events)
            #expect(rig.lab.isRunning == labRuns, "step \(step)")
            #expect(rig.monitor.isActive == motionRuns, "step \(step)")
            #expect(rig.streams == (labRuns ? Self.labStreams : motionRuns ? Self.motionStreams : 0), "step \(step)")
            #expect(rig.hubSubscribers == events, "step \(step)")
            #expect(rig.notifications == rig.idleNotifications + (labRuns || motionRuns ? 2 : 0), "step \(step)")
            #expect(rig.switches == [true, true, true], "step \(step)")
        }
        rig.virtual.stopMotion()
    }

    /// Opening and popping the page hundreds of times, with a settled visit each time: one start and one pause
    /// logged per visit, never two subscriptions, and Bluetooth notifications enabled and disabled in pairs.
    @Test func manyVisitsNeverBuildUpSubscriptions() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.setSwitches([true, false, false])
        let enabledBefore = rig.central.notificationRequests.count { $0.enabled }
        let disabledBefore = rig.central.notificationRequests.count { !$0.enabled }
        for visit in 0..<200 {
            await rig.setLab(shown: true)
            #expect(rig.streams == Self.labStreams, "visit \(visit)")
            await rig.simulator.advance(by: .milliseconds(60))
            await rig.setLab(shown: false)
            #expect(rig.streams == 2, "visit \(visit): accelerometer and orientation changes")
        }
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.entries(prefix: "Rotation Lab started") + rig.entries(prefix: "Rotation Lab resumed") == 200)
        #expect(rig.entries(prefix: "Rotation Lab paused") == 200)
        let enabled = rig.central.notificationRequests.count { $0.enabled } - enabledBefore
        let disabled = rig.central.notificationRequests.count { !$0.enabled } - disabledBefore
        #expect(enabled == disabled, "every notification enabled was disabled again")
        #expect(rig.notifications == rig.idleNotifications + 1, "only Motion's accelerometer is left on")
        #expect(!rig.sensors.rotation, "the gyroscope, off in Motion, is off again")
        rig.virtual.stopMotion()
    }

    // MARK: Closing, hidden work, commands

    /// Closing the dashboard on the lab, on another tab with the page pushed, or after popping it: nothing
    /// runs afterwards and nothing starts again.
    @Test(arguments: [DashboardTab.motion, .liveEvents, .haptics])
    func closingLeavesNothingRunning(on tab: DashboardTab) async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.setSwitches([true, true, true])
        await rig.setLab(shown: true)
        await rig.show(tab)
        rig.model.close()
        await rig.simulator.advance(by: .seconds(1))
        await rig.untilReleased(toAtMost: 0)
        rig.expectIdle("closed on \(tab)")
        let entries = rig.model.log.entries.count
        await rig.setLab(shown: false)
        await rig.setLab(shown: true)
        await rig.show(.motion)
        await rig.simulator.advance(by: .seconds(2))
        rig.expectIdle("a closed dashboard starts nothing")
        #expect(rig.model.log.entries.count == entries)
        rig.virtual.stopMotion()
    }

    /// With the page pushed but another tab shown, a remote that keeps turning changes nothing in the lab:
    /// no angle, no gesture, no result, no log line. The lab sends nothing to the remote at any time.
    @Test func aHiddenLabProcessesNothingAndTheLabNeverWrites() async throws {
        let rig = try await rig()
        let writes = rig.writes
        await rig.show(.motion)
        await rig.setLab(shown: true)
        await rig.simulator.advance(by: .seconds(2))
        await rig.show(.screen)
        let state = (angle: rig.lab.angle, results: rig.lab.results, entries: rig.model.log.entries.count)
        rig.virtual.startMotion(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 120,
                                          for: .seconds(6)))
        await rig.simulator.advance(by: .seconds(6))
        #expect(rig.lab.angle == state.angle && rig.lab.results == state.results && rig.lab.current == nil)
        #expect(rig.model.log.entries.count == state.entries)
        rig.expectIdle("the lab is hidden")
        #expect(rig.writes == writes, "measuring sends no command")
        rig.virtual.stopMotion()
    }

    // MARK: Exclusive operation

    /// An exclusive operation through navigation: a lab running when it starts goes on; once left (another tab,
    /// the page popped, the background) it doesn't start again until the operation ends, and neither does Motion.
    @Test func anExclusiveOperationHoldsThroughNavigation() async throws {
        let rig = try await rig()
        await rig.show(.motion)
        await rig.setSwitches([true, true, true])
        await rig.setLab(shown: true)
        rig.model.exclusiveOperation = "Reserved by the app"
        await rig.simulator.settle()
        #expect(rig.lab.isRunning, "running, it goes on")

        await rig.show(.remote)
        await rig.show(.motion)
        #expect(!rig.lab.isRunning && rig.streams == 0)
        #expect(rig.lab.unavailableReason == "Reserved by the app")
        rig.model.sceneChanged(to: .background)
        rig.model.sceneChanged(to: .active)
        await rig.setLab(shown: false)
        #expect(rig.streams == 0, "Motion doesn't start either")
        await rig.setLab(shown: true)
        #expect(!rig.lab.isRunning && rig.streams == 0)
        #expect(rig.entries(prefix: "Rotation Lab refused") >= 1)
        #expect(rig.switches == [true, true, true])

        rig.model.exclusiveOperation = nil
        await rig.simulator.settle()
        #expect(rig.lab.isRunning && rig.streams == Self.labStreams && !rig.monitor.isActive)
        rig.virtual.stopMotion()
    }

    // MARK: Virtual remote

    /// XRCDemo's virtual remote: kept in the background, its paired readings (same instant) measured like a
    /// real remote's, a half turn recognized, the results kept across tabs and the background.
    @Test func aVirtualRemoteWorksLikeAPhysicalOne() async throws {
        let rig = try await rig(motion: Self.turn(degreesPerSecond: -180, for: .seconds(1)))
        await rig.show(.motion)
        await rig.setLab(shown: true)
        await rig.simulator.advance(by: .seconds(5))
        let result = try #require(rig.lab.results.first)
        #expect(result.direction == .clockwise && result.size == .half)
        // The scenario turns from 1.5 s to 2.5 s, but its readings at those two instants are already, or still,
        // at rest: 19 readings at 180 °/s, 50 ms apart, which integrate to 171°, whatever the method.
        #expect(abs(rig.lab.angle - 171) < 2, "angle \(rig.lab.angle)")

        rig.model.sceneChanged(to: .background)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.model.remote.connectionState == .connected, "a virtual remote is never released")
        #expect(!rig.lab.isRunning && rig.streams == 0)
        rig.model.sceneChanged(to: .active)
        await rig.show(.liveEvents)
        await rig.show(.motion)
        await rig.simulator.advance(by: .seconds(1))
        #expect(rig.lab.isRunning && rig.lab.results == [result], "results survive the background and tab switches")
        #expect(abs(rig.lab.angle) < 1, "a new reference")
        rig.virtual.stopMotion()
    }
}

/// A small, reproducible generator (SplitMix64).
private struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next(_ bound: Int) -> Int {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(bound))
    }
}
#endif
