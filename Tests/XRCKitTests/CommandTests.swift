import Foundation
import Testing
@testable import XRCKit

@MainActor
@Suite("Commands")
struct CommandTests {
    private func connected(_ firmware: SimulatedFirmware = .v22()) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: firmware)
        let h = Harness(world: world)
        h.remote.identifyPulseInterval = .milliseconds(5)
        h.remote.identifyDisplayDuration = .milliseconds(30)
        try await h.select(a)
        return (h, a)
    }

    @Test("A vibration is sent as Free Haptic steps, on 2.1.x and 2.2 alike",
          arguments: [SimulatedFirmware.v22(), .legacy212])
    func vibrationEncoding(firmware: SimulatedFirmware) async throws {
        let (h, a) = try await connected(firmware)
        try await h.remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(1500)))
        #expect(h.central.writes.count == 1)
        #expect(h.central.writes[0].id == a.id)
        #expect(h.central.writes[0].attribute == GATT.freeHaptic)
        #expect(h.central.writes[0].data == Data([0xFF, 0xCA]))
        #expect(XRCVibration.standard.encoded == Data([0x89]))
        #expect(XRCVibration.short.encoded == Data([0x83]))
        #expect(XRCVibration.long.encoded == Data([0xDD]))
        #expect(try XRCVibration(strength: .light, duration: .milliseconds(20)).encoded == Data([0x40]))
    }

    @Test("isVibrating lasts for the requested duration")
    func isVibrating() async throws {
        let (h, _) = try await connected()
        try await h.remote.vibrate(XRCVibration(duration: .milliseconds(40)))
        #expect(h.remote.isVibrating)
        try await Task.sleep(for: .milliseconds(150))
        #expect(!h.remote.isVibrating)
    }

    @Test("Vibration durations are validated")
    func vibrationValidation() throws {
        #expect(throws: XRCError.self) { try XRCVibration(duration: .milliseconds(19)) }
        #expect(throws: XRCError.self) { try XRCVibration(duration: .milliseconds(2001)) }
        #expect(throws: XRCError.self) { try XRCVibration(duration: .zero) }
        _ = try XRCVibration(duration: .milliseconds(20))
        _ = try XRCVibration(duration: .seconds(2))
    }

    @Test("Commands without a selection or a connection are refused")
    func refusedWhenNotConnected() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001")
        let h = Harness(world: world)
        await #expect(throws: XRCError.noSelection) { try await h.remote.vibrate() }
        await #expect(throws: XRCError.noSelection) { try await h.remote.identify() }
        try await h.select(a)
        a.leaveRange()
        await h.settle()
        await #expect(throws: XRCError.notConnected) { try await h.remote.vibrate() }
        #expect(h.central.writes.isEmpty)
    }

    @Test("Errors reported by the remote are passed on")
    func remoteErrors() async throws {
        let (h, a) = try await connected()
        a.nextWriteError = .busy
        await #expect(throws: XRCError.busy) { try await h.remote.vibrate() }
        #expect(!h.remote.isVibrating)
        a.nextWriteError = .communicationFailed("ATT error 14")
        await #expect(throws: XRCError.communicationFailed("ATT error 14")) { try await h.remote.identify() }
        try await h.remote.vibrate()
        #expect(h.remote.isVibrating)
    }

    @Test("identify() shows the name, pulses three times, then clears its text",
          arguments: [SimulatedFirmware.v22(), .legacy212])
    func identify(firmware: SimulatedFirmware) async throws {
        let (h, _) = try await connected(firmware)
        try await h.remote.identify()
        let pulse = Data([0xC4])
        #expect(h.central.writes.map(\.attribute) == [GATT.screenText, GATT.freeHaptic, GATT.freeHaptic, GATT.freeHaptic])
        #expect(h.central.writes.map(\.data) == [Data("XRC-0001".utf8), pulse, pulse, pulse])
        try await Task.sleep(for: .milliseconds(120))
        #expect(h.central.writes.last?.attribute == GATT.screenText)
        #expect(h.central.writes.last?.data == Data([0x20]))
    }

    @Test("identify() without a screen only pulses; it never clears after a disconnection")
    func identifyWithoutScreen() async throws {
        let (h, a) = try await connected(.v22(features: SimulatedFirmware.allFeatures & ~CapabilitiesRecord.screenText))
        try await h.remote.identify()
        #expect(h.central.writes.map(\.attribute) == [GATT.freeHaptic, GATT.freeHaptic, GATT.freeHaptic])

        let (h2, b) = try await connected()
        try await h2.remote.identify()
        b.leaveRange()
        try await Task.sleep(for: .milliseconds(120))
        #expect(h2.central.writes.count == 4)
        _ = a
    }

    @Test("A disconnection during a vibration resets isVibrating")
    func disconnectionDuringVibration() async throws {
        let (h, a) = try await connected()
        try await h.remote.vibrate(.long)
        a.leaveRange()
        await h.settle()
        #expect(!h.remote.isVibrating)
    }
}
