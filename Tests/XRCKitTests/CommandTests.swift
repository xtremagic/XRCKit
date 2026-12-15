import Foundation
import Testing
@testable import XRCKit

@MainActor
@Suite("Commands")
struct CommandTests {
    private func connected(_ firmware: SimulatedFirmware = .modern()) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: firmware)
        let h = Harness(world: world)
        try await h.select(a)
        return (h, a)
    }

    @Test("Vibration is encoded as strength and little-endian milliseconds")
    func vibrationEncoding() async throws {
        let (h, a) = try await connected()
        try await h.remote.vibrate(XRCVibration(strength: .strong, duration: .milliseconds(1500)))
        #expect(h.central.writes.count == 1)
        #expect(h.central.writes[0].id == a.id)
        #expect(h.central.writes[0].attribute == XRCProtocol.vibration)
        #expect(h.central.writes[0].data == Data([3, 0xDC, 0x05]))
        #expect(XRCVibration.standard.encoded == Data([2, 200, 0]))
        #expect(XRCVibration.short.encoded == Data([2, 80, 0]))
        #expect(XRCVibration.long.encoded == Data([3, 0x58, 0x02]))
        #expect(try XRCVibration(strength: .light, duration: .milliseconds(20)).encoded == Data([1, 20, 0]))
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

    @Test("Identify writes 0x01")
    func identify() async throws {
        let (h, _) = try await connected()
        try await h.remote.identify()
        #expect(h.central.writes.map(\.data) == [Data([1])])
        #expect(h.central.writes.map(\.attribute) == [XRCProtocol.identify])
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

@MainActor
@Suite("Firmware compatibility")
struct FirmwareTests {
    @Test("Firmware 2.2: version reported, no update required")
    func modern() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .modern(version: "2.2.0"))
        let h = Harness(world: world)
        try await h.select(a)
        #expect(h.remote.firmwareVersion == "2.2.0")
        #expect(!h.remote.isFirmwareUpdateRequired)
    }

    @Test("Firmware without the public protocol: update required, commands refused, no events")
    func legacy() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .legacy())
        let h = Harness(world: world)
        let recorder = EventRecorder(h.remote.events())
        try await h.select(a)
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.isFirmwareUpdateRequired)
        #expect(h.remote.firmwareVersion == nil)
        await #expect(throws: XRCError.firmwareUpdateRequired) { try await h.remote.vibrate() }
        await #expect(throws: XRCError.firmwareUpdateRequired) { try await h.remote.identify() }
        h.central.inject(.valueUpdated(id: a.id, attribute: XRCProtocol.button,
                                       value: ButtonReport(isPressed: true, sequence: 1).data, receivedAt: .now))
        await h.settle()
        #expect(recorder.events.isEmpty)
        #expect(h.central.writes.isEmpty)
    }

    @Test("Protocol version below 2.2 requires an update")
    func oldProtocolVersion() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .modern(version: "2.1.9", major: 2, minor: 1))
        let h = Harness(world: world)
        try await h.select(a)
        #expect(h.remote.isFirmwareUpdateRequired)
        await #expect(throws: XRCError.firmwareUpdateRequired) { try await h.remote.vibrate() }
    }

    @Test("A later protocol version is accepted")
    func laterProtocolVersion() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .modern(version: "3.0.0", major: 3, minor: 0))
        let h = Harness(world: world)
        try await h.select(a)
        #expect(!h.remote.isFirmwareUpdateRequired)
        try await h.remote.vibrate()
    }

    @Test("A feature the remote doesn't declare is refused")
    func missingFeature() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .modern(features: 0b001))
        let h = Harness(world: world)
        try await h.select(a)
        await #expect(throws: XRCError.firmwareUpdateRequired) { try await h.remote.vibrate() }
        await #expect(throws: XRCError.firmwareUpdateRequired) { try await h.remote.identify() }
        a.press()
        await h.settle()
        #expect(h.remote.isButtonPressed == true)
    }

    @Test("The firmware version and the update flag are cleared when the selection changes")
    func clearedOnChange() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-0001", firmware: .modern(version: "2.2.0"))
        let b = world.add("XRC-0002", firmware: .legacy())
        let h = Harness(world: world)
        try await h.select(b)
        #expect(h.remote.isFirmwareUpdateRequired)
        try await h.select(a)
        #expect(!h.remote.isFirmwareUpdateRequired)
        #expect(h.remote.firmwareVersion == "2.2.0")
        h.remote.forget()
        #expect(h.remote.firmwareVersion == nil)
    }
}
