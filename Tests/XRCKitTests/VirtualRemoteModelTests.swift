import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

// The virtual firmware's main loop, as firmware 2.1.x runs it (`main.cpp`, `BLE.cpp`): a queue of 10
// messages that a vibration stops, inputs read again when it ends.
@MainActor
@Suite("Virtual firmware 2.1.x main loop")
struct VirtualRemoteModelTests {
    private static let vibration = Data([0x45])   // strength 1, 120 ms

    private func vibratingRemote() -> SimulatedRemote {
        let world = SimulatedWorld()
        let remote = world.add("A", firmware: .v2_1_2)
        remote.received(Self.vibration, on: FirmwareAttribute.freeHaptic)
        return remote
    }

    @Test("During a vibration the queue keeps 10 commands and loses the others without an error")
    func queueOfTen() {
        let remote = vibratingRemote()
        #expect(remote.isVibrating)
        for index in 0..<12 { remote.received(Data("\(index)".utf8), on: FirmwareAttribute.screenText) }
        #expect(remote.droppedCommands == ["screen text", "screen text"])
        #expect(remote.screen.pendingDrawCount == 10)
        #expect(remote.screen.content == .blank)
        remote.finishPlayback()
        #expect(remote.screen.content == .text("9"))
        #expect(remote.screen.pendingDrawCount == 0)
    }

    @Test("A vibration from the queue blocks the loop again: the commands after it wait for its end")
    func queuedVibration() {
        let remote = vibratingRemote()
        remote.received(Self.vibration, on: FirmwareAttribute.freeHaptic)
        remote.received(Data("A".utf8), on: FirmwareAttribute.screenText)
        remote.finishPlayback()
        #expect(remote.isVibrating)
        #expect(remote.playbacks.count == 2)
        #expect(remote.screen.content == .blank)
        #expect(remote.screen.pendingDrawCount == 1)
        remote.finishPlayback()
        #expect(remote.screen.content == .text("A"))
    }

    @Test("Writes the firmware can't handle as meant are recorded")
    func malformedWrites() {
        let world = SimulatedWorld()
        let remote = world.add("A", firmware: .v2_1_2)
        remote.received(Data([1, 2]), on: FirmwareAttribute.hapticSequence)
        remote.received(Data(repeating: 0x41, count: 60), on: FirmwareAttribute.screenText)
        #expect(remote.malformedWrites.count == 2)
    }

    @Test("Tasks waiting for the same instant wake in the order they started waiting, every run")
    func sameDeadlineOrder() async {
        let world = SimulatedWorld()
        let clock = world.clock
        for _ in 0..<50 {
            var order: [Int] = []
            let deadline = clock.now + .milliseconds(10)
            for index in 0..<4 {
                Task { @MainActor in
                    try? await clock.sleep(until: deadline)
                    order.append(index)
                }
                await world.settle()
            }
            await world.advance(by: .milliseconds(10))
            #expect(order == [0, 1, 2, 3])
        }
    }
}
