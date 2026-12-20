import Foundation
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Suite("Virtual remotes: time")
struct ClockScenarioTests {
    @Test("Manual time moves only when advanced, deadline by deadline")
    func manual() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let clock = try #require(simulator.virtualClock)
        let start = clock.now
        let events = Recorder(remote.events())
        await simulator.settle()
        virtual.tap()
        await simulator.settle()
        #expect(clock.now == start)
        #expect(clock.waitingTaskCount >= 1)   // the tap window
        #expect(events.values.isEmpty)
        await simulator.advance(by: .seconds(60))
        #expect(clock.now == start + .seconds(60))
        #expect(events.kinds == [.tap])
    }

    @Test("run() gives up after its time limit when the operation waits for something time doesn't bring")
    func runTimeLimit() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        virtual.startMotion(.flat())
        let start = simulator.now
        await #expect(throws: XRCError.timedOut) {
            try await simulator.run(timeLimit: .seconds(5)) {
                for await _ in remote.events() {}
            }
        }
        #expect(simulator.now - start <= .seconds(5))
        virtual.stopMotion()
    }

    @Test("A cancelled wait ends at once, without moving time")
    func cancellation() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote()
        virtual.leaveRange()
        let remote = simulator.makeRemote()
        try await remote.select(virtual.nearbyRemote)
        let waiting = Task { try await remote.waitUntilConnected(timeout: .seconds(30)) }
        await simulator.settle()
        let before = simulator.now
        waiting.cancel()
        await #expect(throws: XRCError.cancelled) { try await waiting.value }
        #expect(simulator.now == before)
    }

    @Test("Real time: the same API, on the device's clock")
    func realTime() async throws {
        let simulator = XRCSimulator(timing: .realTime)
        #expect(simulator.virtualClock == nil)
        let virtual = simulator.addRemote()
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let events = Recorder(remote.events(taps: .immediate))
        await simulator.settle()
        virtual.doubleTap()
        await simulator.settle()
        #expect(events.kinds == [.tap, .doubleTap])
    }
}
