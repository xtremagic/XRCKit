import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

private let serviceAttribute = UUID(uuidString: "00000000-1111-2222-3333-666666666666")!

/// What XRCKit holds between operations: nothing open, nothing waiting, no task sleeping, once the work
/// and its consumers are gone; and no object kept alive after its owners let it go.
@MainActor
@Suite("Resources")
struct ResourceTests {
    private func connected() async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy212)
        a.playbackEnd = .afterDuration
        a.extraAttributes = [serviceAttribute]
        a.extraValues[serviceAttribute] = Data([1])
        let h = Harness(world: world)
        h.remote.identifyPulseInterval = .milliseconds(5)
        h.remote.identifyDisplayDuration = .milliseconds(30)
        try await h.select(a)
        return (h, a)
    }

    /// Nothing left between operations.
    private func expectIdle(_ h: Harness, _ a: SimulatedRemote, cycle: Int = 0,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(h.remote.hub.subscriberCount == 0, "cycle \(cycle)", sourceLocation: sourceLocation)
        #expect(h.remote.motion.streamCount == 0, "cycle \(cycle)", sourceLocation: sourceLocation)
        #expect(h.remote.haptics.waiterCount == 0, "cycle \(cycle)", sourceLocation: sourceLocation)
        #expect(h.remote.waiterCount == 0, "cycle \(cycle)", sourceLocation: sourceLocation)
        #expect(!XRCMaintenanceSession.isRegistered(a.id), "cycle \(cycle)", sourceLocation: sourceLocation)
        #expect(h.world.clock.waitingTaskCount == 0, "cycle \(cycle)", sourceLocation: sourceLocation)
    }

    /// One round of everything an app does: streams, motion, haptics, waits, a maintenance session, an
    /// image cut midway, a lost connection; every consumer and task stopped at the end.
    private func cycle(_ h: Harness, _ a: SimulatedRemote) async throws {
        let events = EventRecorder(h.remote.events())
        let immediate = EventRecorder(h.remote.events(taps: .immediate))
        let accelerations = StreamRecorder(h.remote.motion.accelerations())
        let orientations = StreamRecorder(h.remote.motion.orientationChanges())
        await h.settle()
        a.startMotion(.shake(for: .milliseconds(200)))
        a.tap()
        a.click()
        await h.advance(.milliseconds(400))

        try await h.remote.vibrate(XRCVibration(strength: .medium, duration: .milliseconds(100)))
        let finished = Task { @MainActor in try? await h.remote.haptics.waitUntilFinished() }
        await h.advance(.milliseconds(200))
        _ = await finished.value
        try await h.remote.waitUntilConnected(timeout: .seconds(1))

        let session = try await h.remote.beginMaintenanceSession()
        let first = try await session.notifications(from: serviceAttribute)
        let second = try await session.notifications(from: serviceAttribute)
        let reader = Task { for await _ in second {} }
        a.send(Data([2]), from: serviceAttribute)
        await h.settle()
        reader.cancel()
        await h.settle()
        #expect(session.streamCount == 1)
        session.end()
        _ = first
        #expect(session.streamCount == 0)

        a.holdsWrites = [GATT.screenImage]
        let image = Task { @MainActor in try? await h.remote.screen.show(XRCScreenImage.allLit) }
        await h.settle()
        image.cancel()
        a.holdsWrites = []
        a.releaseHeldWrite()
        _ = await image.value

        let waiting = h.remote.waitTask(timeout: .seconds(30))
        a.leaveRange()
        await h.settle()
        a.returnToRange()
        await h.advance(.seconds(5))
        #expect(await waiting.value == nil)
        #expect(h.remote.connectionState == .connected)

        // A virtual remote keeps sending its last reading until stopMotion(), as a remote left still does.
        a.stopMotion()
        events.cancel(); immediate.cancel(); accelerations.cancel(); orientations.cancel()
        await h.settle()
        // Let the identify-free screen spacing and the last timers run out.
        await h.advance(.seconds(1))
    }

    @Test("Repeated cycles leave nothing behind")
    func repeatedCycles() async throws {
        let (h, a) = try await connected()
        expectIdle(h, a)
        for index in 1...25 {
            try await cycle(h, a)
            expectIdle(h, a, cycle: index)
        }
        #expect(h.central.connectRequests.count == 26)
    }

    @Test("Releasing the remote ends its streams, its session and its waits, and frees everything")
    func releaseWhileBusy() async throws {
        weak var weakRemote: XRCRemote?
        weak var weakSession: XRCMaintenanceSession?
        weak var weakWorld: SimulatedWorld?
        weak var weakVirtual: SimulatedRemote?
        weak var weakClock: ManualClock?
        var consumers: [Task<Void, Never>] = []
        var finished: Task<XRCHapticPlayback.End?, Never>?
        do {
            let (h, a) = try await connected()
            let events = h.remote.events()
            let readings = h.remote.motion.accelerations()
            try await h.remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(1000)))
            let haptics = h.remote.haptics
            finished = Task { @MainActor in
                do throws(XRCError) { return try await haptics.waitUntilFinished()?.end } catch { return nil }
            }
            let session = try await h.remote.beginMaintenanceSession()
            let notifications = try await session.notifications(from: serviceAttribute)
            consumers = [Task { for await _ in events {} }, Task { for await _ in readings {} },
                         Task { for await _ in notifications {} }]
            a.startMotion(.shake(for: .seconds(10)))
            // Tasks of the engine and of the virtual remote are asleep on the virtual clock.
            #expect(h.world.clock.waitingTaskCount > 0)
            weakClock = h.world.clock
            await h.advance(.milliseconds(100))
            weakRemote = h.remote
            weakSession = session
            weakWorld = h.world
            weakVirtual = a
        }
        // A regression fails here instead of hanging: whatever still waits after 5 s is cancelled.
        let waiting = consumers + [finished].compactMap { task in task.map { t in Task { _ = await t.value } } }
        let watchdog = Task {
            try await Task.sleep(for: .seconds(5))
            for consumer in consumers { consumer.cancel() }
            finished?.cancel()
        }
        for task in waiting { await task.value }
        watchdog.cancel()
        // The playback in progress ended with the remote, on XRCKit's side.
        #expect(await finished?.value == .connectionEnded)

        for _ in 0..<20 { await Task.yield() }
        #expect(weakRemote == nil)
        #expect(weakSession == nil)
        #expect(weakVirtual == nil)
        #expect(weakWorld == nil)
        // No task stays asleep forever on the clock of a simulator that is gone.
        #expect(weakClock == nil)
    }

    @Test("Simulations running side by side share nothing and free everything")
    func simultaneousSimulations() async throws {
        let suite = self
        let runs = (0..<8).map { _ in
            Task { @MainActor () -> (WeakBox<XRCRemote>, WeakBox<SimulatedWorld>)? in
                guard let (h, a) = try? await suite.connected() else { return nil }
                try? await suite.cycle(h, a)
                suite.expectIdle(h, a)
                return (WeakBox(h.remote), WeakBox(h.world))
            }
        }
        var weakRemotes: [WeakBox<XRCRemote>] = []
        var weakWorlds: [WeakBox<SimulatedWorld>] = []
        for run in runs {
            guard let result = await run.value else { Issue.record("a simulation failed to connect"); continue }
            weakRemotes.append(result.0)
            weakWorlds.append(result.1)
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(weakRemotes.count == 8)
        #expect(weakRemotes.allSatisfy { $0.value == nil })
        #expect(weakWorlds.allSatisfy { $0.value == nil })
    }
}

private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}
