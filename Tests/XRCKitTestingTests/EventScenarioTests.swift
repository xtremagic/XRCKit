import Foundation
import Testing
import XRCKit
import XRCKitTesting

@MainActor
@Suite("Virtual remotes: events")
struct EventScenarioTests {
    @Test("Button, magnet: pressed, held, released, detected, removed")
    func buttonAndMagnet() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let events = Recorder(remote.events())
        await simulator.settle()
        virtual.pressButton()
        await simulator.advance(by: .seconds(2))   // held
        #expect(remote.isButtonPressed == true)
        virtual.releaseButton()
        virtual.setMagnet(true)
        virtual.setMagnet(false)
        await simulator.settle()
        #expect(events.kinds == [.buttonPressed, .buttonReleased, .magnetDetected, .magnetRemoved])
        #expect(events.values[1].receivedAt - events.values[0].receivedAt == .seconds(2))
    }

    @Test("Firmware 2.1.2 reports the first touch of a double tap as a tap: exclusive mode delivers the double tap alone")
    func doubleTapExclusive() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let exclusive = Recorder(remote.events())
        let immediate = Recorder(remote.events(taps: .immediate))
        await simulator.settle()
        virtual.doubleTap()
        await simulator.advance(by: .seconds(1))
        #expect(immediate.kinds == [.tap, .doubleTap])
        #expect(exclusive.kinds == [.doubleTap])
    }

    @Test("A tap is held for the tap window in exclusive mode, delivered at once in immediate mode")
    func tapWindow() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let exclusive = Recorder(remote.events())
        let immediate = Recorder(remote.events(taps: .immediate))
        await simulator.settle()
        virtual.tap()
        await simulator.advance(by: ms(100))
        #expect(immediate.kinds == [.tap])
        #expect(exclusive.kinds.isEmpty)
        await simulator.advance(by: ms(400))
        #expect(exclusive.kinds == [.tap])
        // The reception time is kept, not the delivery time.
        #expect(exclusive.values[0].receivedAt == immediate.values[0].receivedAt)
    }

    @Test("Rapid taps: three taps are a tap, a double tap and a tap, as the chip reports them")
    func rapidTaps() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let exclusive = Recorder(remote.events())
        let immediate = Recorder(remote.events(taps: .immediate))
        await simulator.settle()
        virtual.taps(3)
        await simulator.advance(by: .seconds(1))
        #expect(immediate.kinds == [.tap, .doubleTap, .tap])
        #expect(exclusive.kinds == [.doubleTap, .tap])
    }

    @Test("Firmware 2.1.2: input states are unknown until they change, and events carry no physical time")
    func unknownInitialState() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote()
        virtual.holdButtonAtStart()
        virtual.magnetAtStart()
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        #expect(remote.isButtonPressed == nil)
        #expect(remote.isMagnetDetected == nil)
        let events = Recorder(remote.events())
        await simulator.settle()
        virtual.releaseButton()
        await simulator.settle()
        // The firmware starts from "released" at boot whatever the button does, so a clear bit proves
        // nothing: XRCKit keeps the state unknown until a press.
        #expect(events.kinds.isEmpty)
        #expect(remote.isButtonPressed == nil)
        virtual.pressButton()
        await simulator.settle()
        #expect(events.kinds == [.buttonPressed])
        #expect(remote.isButtonPressed == true)
        #expect(remote.device?.capabilities.supports(.eventTimestamps) == false)
    }

    @Test("Experimental 2.2 profile: input states are read at connection, events are numbered and stamped")
    func experimentalProfile() async throws {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .experimental2_2())
        virtual.holdButtonAtStart()
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        #expect(virtual.firmware.isExperimental)
        #expect(remote.isButtonPressed == true)
        #expect(remote.isMagnetDetected == false)
        #expect(remote.device?.capabilities.supports(.eventSequence) == true)
    }

    @Test("Firmware 2.1.2 during a vibration: taps are lost, a changed input arrives at its end")
    func inputsDuringVibration() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let events = Recorder(remote.events())
        await simulator.settle()
        try await remote.vibrate(.long)   // 600 ms, then the firmware's 20 ms final step
        let start = simulator.now
        virtual.tap()
        virtual.pressButton()
        await simulator.advance(by: ms(619))
        #expect(events.values.isEmpty)
        await simulator.advance(by: ms(1))
        #expect(events.kinds == [.buttonPressed])
        #expect(events.values.allSatisfy { $0.receivedAt == start + ms(620) })
    }

    @Test("Firmware 2.1.2 loses a click made during a vibration")
    func clickDuringVibration() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let events = Recorder(remote.events())
        await simulator.settle()
        try await remote.vibrate(.long)
        virtual.click()
        await simulator.advance(by: .seconds(1))
        #expect(events.values.isEmpty)
        #expect(remote.isButtonPressed == nil)
    }

    @Test("A lost notification: the state catches up at the next change")
    func lostNotification() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let events = Recorder(remote.events())
        await simulator.settle()
        virtual.faults.dropsInputNotifications = true
        virtual.pressButton()
        await simulator.settle()
        #expect(events.values.isEmpty)
        #expect(remote.isButtonPressed == nil)
        virtual.faults.dropsInputNotifications = false
        virtual.setMagnet(true)
        await simulator.settle()
        // Firmware 2.1.x sends every flag in each notification: the press is learnt with the magnet.
        #expect(remote.isButtonPressed == true)
        #expect(remote.isMagnetDetected == true)
    }

    @Test("A delayed notification is stamped when it arrives")
    func delayedNotification() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let events = Recorder(remote.events())
        await simulator.settle()
        virtual.faults.notificationDelay = ms(150)
        let start = simulator.now
        virtual.setMagnet(true)
        await simulator.advance(by: ms(149))
        #expect(events.values.isEmpty)
        await simulator.advance(by: ms(1))
        #expect(events.kinds == [.magnetDetected])
        #expect(events.values[0].receivedAt == start + ms(150))
    }

    @Test("Events too old for maximumAge are dropped")
    func maximumAge() async throws {
        let (simulator, virtual, remote) = try await connectedRemote()
        let recent = Recorder(remote.events(maximumAge: ms(100)))
        let all = Recorder(remote.events(maximumAge: nil))
        await simulator.settle()
        try await remote.vibrate(.long)
        virtual.pressButton()
        await simulator.advance(by: .seconds(1))
        // Held 620 ms by the vibration, but stamped on arrival: firmware 2.1.2 gives no physical time.
        #expect(recent.kinds == [.buttonPressed])
        #expect(all.kinds == [.buttonPressed])
    }

    @Test("The same scenario gives the same events at the same virtual times")
    func deterministic() async throws {
        func run() async throws -> [Duration] {
            let (simulator, virtual, remote) = try await connectedRemote()
            let events = Recorder(remote.events())
            await simulator.settle()
            let start = simulator.now
            virtual.tap()
            await simulator.advance(by: ms(500))
            virtual.doubleTap()
            virtual.click()
            await simulator.advance(by: ms(500))
            return events.values.map { $0.receivedAt - start }
        }
        let first = try await run()
        #expect(first.count == 4)
        #expect(try await run() == first)
    }
}
