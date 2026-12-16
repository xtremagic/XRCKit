import Foundation
import Testing
@_spi(XRCMaintenance) @testable import XRCKit
@testable import XRCKitTesting

/// A long maintenance operation (`ExampleTransfer`, a made-up service) through XRCKit's engine and the
/// simulator's virtual time: what the maintenance channel guarantees when it succeeds, fails or is cut.
@MainActor
@Suite("Maintenance channel: transfers")
struct MaintenanceTransferTests {
    private static let payload = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) })

    private func connected(_ name: String = "XRC-0001", in world: SimulatedWorld = SimulatedWorld(),
                           service: Bool = true) async throws -> (Harness, SimulatedRemote, ExampleTransferService?) {
        let a = world.add(name, firmware: .legacy212)
        a.playbackEnd = .afterDuration
        let transfer = service ? ExampleTransferService(on: a) : nil
        let h = Harness(world: world, store: world.store(for: name))
        try await h.select(a)
        return (h, a, transfer)
    }

    private func start(_ payload: Data = Self.payload, on h: Harness,
                       timeout: Duration = .seconds(5)) -> Task<ExampleTransfer.Failure?, Never> {
        let remote = h.remote
        let clock = h.world.clock
        return Task { @MainActor () -> ExampleTransfer.Failure? in
            do throws(ExampleTransfer.Failure) {
                try await ExampleTransfer.send(payload, to: remote, clock: clock, completionTimeout: timeout)
                return nil
            } catch { return error }
        }
    }

    /// Runs a transfer to its end while the simulator moves time forward.
    private func send(_ payload: Data = Self.payload, on h: Harness,
                      timeout: Duration = .seconds(5)) async throws -> ExampleTransfer.Failure? {
        let task = start(payload, on: h, timeout: timeout)
        return try await h.run { await task.value }
    }

    private func dataWrites(_ h: Harness) -> [Data] {
        h.central.writes.filter { $0.attribute == ExampleTransferService.data }.map(\.data)
    }

    /// The remote is back to normal: no session, the service's notifications off, commands accepted.
    private func expectBackToNormal(_ h: Harness, _ a: SimulatedRemote,
                                    sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await h.settle()
        #expect(!h.remote.isInMaintenance, sourceLocation: sourceLocation)
        #expect(!h.central.isNotifying(ExampleTransferService.status, on: a.id), sourceLocation: sourceLocation)
        try await h.remote.vibrate(XRCVibration(strength: .light, duration: .milliseconds(100)))
        await h.advance(.milliseconds(200))
        #expect(!h.remote.isVibrating, sourceLocation: sourceLocation)
    }

    @Test("A transfer goes through in packets of the connection's length, then the session ends")
    func normal() async throws {
        let (h, a, service) = try await connected()
        a.maximumWriteLength = 244
        #expect(try await send(on: h) == nil)
        #expect(service?.completed == [Self.payload])
        #expect(dataWrites(h).map(\.count) == [244, 244, 244, 244, 24])
        #expect(h.central.connectRequests.count == 1)
        try await expectBackToNormal(h, a)
    }

    @Test("A remote that restarts when done: the session ends with the link, XRCKit reconnects, no work resumes")
    func restartAfterCompletion() async throws {
        let (h, a, service) = try await connected()
        service?.restartsWhenComplete = true
        #expect(try await send(on: h) == nil)
        await h.advance(.seconds(2))
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.lastDisconnection != nil)
        #expect(dataWrites(h).count == 6)
        // The status after the restart is read in a new session.
        let session = try await h.remote.beginMaintenanceSession()
        #expect(try await session.read(ExampleTransferService.status).first == ExampleTransferService.State.complete.rawValue)
        session.end()
        try await expectBackToNormal(h, a)
    }

    @Test("A refused start: nothing else is sent, the remote is back to normal")
    func refused() async throws {
        let (h, a, service) = try await connected()
        service?.refuseStarts(true)
        #expect(try await send(on: h) == .channel(.communicationFailed("refused")))
        #expect(dataWrites(h).isEmpty)
        try await expectBackToNormal(h, a)
        service?.refuseStarts(false)
        #expect(try await send(on: h) == nil)
    }

    @Test("An unavailable remote: no selection, out of range, Bluetooth off")
    func unavailable() async throws {
        let world = SimulatedWorld()
        let unselected = Harness(world: world)
        #expect(try await send(on: unselected) == .channel(.noSelection))
        let (h, a, _) = try await connected(in: world)
        a.leaveRange()
        await h.settle()
        #expect(try await send(on: h) == .channel(.notConnected))
        a.returnToRange()
        await h.settle()
        h.world.setAvailability(.poweredOff)
        await h.settle()
        #expect(try await send(on: h) == .channel(.notConnected))
        #expect(dataWrites(h).isEmpty)
    }

    @Test("A remote without the service: detected before anything is written")
    func missingService() async throws {
        let (h, a, _) = try await connected(service: false)
        #expect(try await send(on: h) == .missingService)
        #expect(h.central.writes.isEmpty)
        try await expectBackToNormal(h, a)
    }

    @Test("A transfer already in progress: a second one is refused, the first one completes")
    func alreadyRunning() async throws {
        let (h, _, service) = try await connected()
        let first = start(on: h)
        await h.settle(5)
        #expect(h.remote.isInMaintenance)
        #expect(try await send(on: h) == .channel(.busy))
        #expect(try await h.run { await first.value } == nil)
        #expect(service?.completed.count == 1)
    }

    @Test("Cancelled midway: nothing more is sent, and a new transfer starts afresh")
    func cancellation() async throws {
        let (h, a, service) = try await connected()
        a.holdsWrites = [ExampleTransferService.data]
        let task = start(on: h)
        await h.settle()
        a.releaseHeldWrite()
        await h.settle()
        #expect(dataWrites(h).count == 1)
        task.cancel()
        a.holdsWrites = []
        a.releaseHeldWrite()
        #expect(await task.value == .channel(.cancelled))
        #expect(dataWrites(h).count == 2)
        #expect(service?.state == .receiving)
        try await expectBackToNormal(h, a)
        #expect(try await send(on: h) == nil)
        #expect(service?.completed == [Self.payload])
    }

    @Test("A write refused midway ends the transfer; the next one succeeds")
    func interruptedCommunication() async throws {
        let (h, a, service) = try await connected()
        var count = 0
        a.afterWrite = { attribute in
            guard attribute == ExampleTransferService.data else { return }
            count += 1
            if count == 3 { a.nextWriteError = .communicationFailed("ATT error 14") }
        }
        #expect(try await send(on: h) == .channel(.communicationFailed("ATT error 14")))
        #expect(dataWrites(h).count == 3)
        try await expectBackToNormal(h, a)
        a.afterWrite = nil
        #expect(try await send(on: h) == nil)
        #expect(service?.completed == [Self.payload])
    }

    @Test("Connection lost midway: the session ends for good, nothing resumes after reconnection")
    func connectionLost() async throws {
        let (h, a, service) = try await connected()
        a.holdsWrites = [ExampleTransferService.data]
        let task = start(on: h)
        await h.settle()
        a.leaveRange()
        #expect(await task.value == .channel(.notConnected))
        #expect(service?.state == .idle)
        a.holdsWrites = []
        a.returnToRange()
        await h.advance(.seconds(5))
        #expect(h.remote.connectionState == .connected)
        let written = h.central.writes.count
        await h.advance(.seconds(30))
        #expect(h.central.writes.count == written)
        try await expectBackToNormal(h, a)
        #expect(try await send(on: h) == nil)
    }

    @Test("A missing notification: the client's own deadline, on the engine's clock, ends the wait")
    func missingNotification() async throws {
        let (h, a, service) = try await connected()
        service?.silentCompletion = true
        let started = ContinuousClock.now
        let virtualStart = h.world.now
        #expect(try await send(on: h, timeout: .seconds(20)) == .noCompletion)
        #expect(h.world.now - virtualStart >= .seconds(20))
        #expect(ContinuousClock.now - started < .seconds(5))
        // The data arrived; only the report was missing.
        #expect(service?.completed == [Self.payload])
        try await expectBackToNormal(h, a)
    }

    @Test("An unexpected status value is reported as such")
    func unexpectedResponse() async throws {
        let (h, a, service) = try await connected()
        service?.garbledCompletion = true
        #expect(try await send(on: h) == .unexpectedStatus(Data([0xFF])))
        try await expectBackToNormal(h, a)
    }

    @Test("A write without an answer times out after 10 s; the connection is reopened, the session isn't")
    func timeout() async throws {
        let (h, a, service) = try await connected()
        var count = 0
        a.afterWrite = { attribute in
            guard attribute == ExampleTransferService.data else { return }
            count += 1
            if count == 2 { a.faults.withholdsWriteResponses = true }
        }
        let virtualStart = h.world.now
        #expect(try await send(on: h) == .channel(.timedOut))
        #expect(h.world.now - virtualStart >= .seconds(10))
        a.faults.withholdsWriteResponses = false
        a.afterWrite = nil
        await h.advance(.seconds(5))
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.lastDisconnection != nil)
        #expect(service?.state == .idle)
        try await expectBackToNormal(h, a)
        #expect(try await send(on: h) == nil)
    }

    @Test("Several remotes: transfers run side by side, and a failure on one leaves the other alone")
    func severalRemotes() async throws {
        let world = SimulatedWorld()
        let (ha, a, serviceA) = try await connected("XRC-0001", in: world)
        let (hb, b, serviceB) = try await connected("XRC-0002", in: world)
        let other = Data(Self.payload.reversed())
        let first = start(on: ha)
        let second = start(other, on: hb)
        #expect(try await ha.run { await first.value } == nil)
        #expect(try await hb.run { await second.value } == nil)
        #expect(serviceA?.completed == [Self.payload])
        #expect(serviceB?.completed == [other])
        // A fails midway; B is untouched.
        a.holdsWrites = [ExampleTransferService.data]
        let failing = start(on: ha)
        let healthy = start(other, on: hb)
        await ha.settle()
        a.leaveRange()
        #expect(await failing.value == .channel(.notConnected))
        #expect(try await hb.run { await healthy.value } == nil)
        #expect(serviceB?.completed == [other, other])
        try await expectBackToNormal(hb, b)
    }
}
