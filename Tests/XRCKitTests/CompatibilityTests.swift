import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@MainActor
@Suite("Firmware compatibility")
struct CompatibilityTests {
    private func connected(_ firmware: SimulatedFirmware) async throws -> (Harness, SimulatedRemote) {
        let world = SimulatedWorld()
        let a = world.add("XRC", firmware: firmware)
        let h = Harness(world: world)
        try await h.select(a)
        return (h, a)
    }

    @Test("Firmware 2.1.2, the reference: verified, every feature it has, update recommended")
    func legacy212() async throws {
        let (h, _) = try await connected(.legacy212)
        let device = try #require(h.remote.device)
        #expect(h.remote.connectionState == .connected)
        #expect(device.firmwareVersion == "2.1.2")
        #expect(device.support == .verified)
        #expect(device.isUpdateRecommended)
        #expect(device.capabilities.features == [.button, .magnet, .tap, .doubleTap, .vibration, .hapticEffects,
                                                 .screenText, .screenImage, .accelerometer, .gyroscope])
        #expect(!device.capabilities.supports(.eventSequence))
        #expect(!device.capabilities.supports(.eventTimestamps))
        try await h.remote.vibrate()
    }

    @Test("Another 2.1.x version is assumed compatible, not verified")
    func otherLegacyVersion() async throws {
        let (h, _) = try await connected(.legacy(version: "2.1.1-dev"))
        #expect(h.remote.device?.firmwareVersion == "2.1.1-dev")
        #expect(h.remote.device?.support == .assumedCompatible)
    }

    @Test("The first 2.1 build: no version, no screen image, assumed compatible")
    func legacyWithoutVersion() async throws {
        let (h, _) = try await connected(.legacy(version: nil))
        let device = try #require(h.remote.device)
        #expect(device.firmwareVersion == nil)
        #expect(device.support == .assumedCompatible)
        #expect(!device.capabilities.supports(.screenImage))
        #expect(device.capabilities.supports(.screenText))
    }

    @Test("Protocol 2.2: version from Device Information, event numbering, no update recommended")
    func v22() async throws {
        let (h, _) = try await connected(.v22(version: "2.2.0"))
        let device = try #require(h.remote.device)
        #expect(device.firmwareVersion == "2.2.0")
        // No 2.2 firmware has been checked yet.
        #expect(device.support == .assumedCompatible)
        #expect(!device.isUpdateRecommended)
        #expect(device.capabilities.supports(.eventSequence))
        // Announced by the remote, but not listed until XRCKit synchronizes clocks.
        #expect(!device.capabilities.supports(.eventTimestamps))
    }

    @Test("Protocol 2.2 minor versions above 2 are accepted; unknown feature bits are ignored")
    func laterMinorVersion() async throws {
        let (h, _) = try await connected(.v22(version: "2.5.0", minor: 5, features: 0xFFFF_FFFF))
        #expect(h.remote.device?.support == .assumedCompatible)
        #expect(h.remote.device?.capabilities.supports(.vibration) == true)
        try await h.remote.vibrate()
    }

    @Test("A feature the remote doesn't declare is refused with unsupported")
    func missingFeature() async throws {
        let features = SimulatedFirmware.allFeatures & ~CapabilitiesRecord.vibration & ~CapabilitiesRecord.magnet
        let (h, a) = try await connected(.v22(features: features))
        #expect(h.remote.device?.capabilities.supports(.vibration) == false)
        #expect(h.remote.isMagnetDetected == nil)
        await #expect(throws: XRCError.unsupported(.vibration)) { try await h.remote.vibrate() }
        await #expect(throws: XRCError.unsupported(.vibration)) { try await h.remote.identify() }
        a.press()
        await h.settle()
        #expect(h.remote.isButtonPressed == true)
        #expect(h.central.writes.isEmpty)
    }

    @Test("Unsupported firmware stays connected, refuses commands and delivers no event",
          arguments: [SimulatedFirmware.v22(major: 3, minor: 0), .v22(major: 2, minor: 1), .unknown])
    func unsupported(firmware: SimulatedFirmware) async throws {
        let (h, a) = try await connected(firmware)
        let recorder = EventRecorder(h.remote.events())
        #expect(h.remote.connectionState == .connected)
        #expect(h.remote.device?.support == .unsupported)
        #expect(h.remote.device?.capabilities == XRCCapabilities.none)
        #expect(h.remote.device?.isUpdateRecommended == false)
        await #expect(throws: XRCError.incompatibleFirmware) { try await h.remote.vibrate() }
        h.central.inject(.valueUpdated(id: a.id, attribute: GATT.inputEvents, value: a.buttonRecord(true, sequence: 1),
                                       receivedAt: h.world.now))
        await h.settle()
        #expect(recorder.events.isEmpty)
        #expect(h.remote.isButtonPressed == nil)
        #expect(h.central.writes.isEmpty)
    }

    @Test("Malformed capabilities: unsupported")
    func malformedCapabilities() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC", firmware: .v22())
        a.extraValues[GATT.capabilities] = Data([2])
        a.firmware = .unknown
        a.extraAttributes = [GATT.capabilities]
        let h = Harness(world: world)
        try await h.select(a)
        #expect(h.remote.device?.support == .unsupported)
    }

    @Test("Device information is kept while disconnected and cleared when the selection changes")
    func deviceLifetime() async throws {
        let world = SimulatedWorld()
        let a = world.add("XRC-A", firmware: .legacy212)
        let b = world.add("XRC-B", firmware: .v22(version: "2.2.0"))
        let h = Harness(world: world)
        try await h.select(a)
        #expect(h.remote.device?.firmwareVersion == "2.1.2")
        a.leaveRange()
        await h.settle()
        #expect(h.remote.device?.firmwareVersion == "2.1.2")
        try await h.select(b)
        #expect(h.remote.device?.firmwareVersion == "2.2.0")
        h.remote.forget()
        #expect(h.remote.device == nil)
    }

    @Test("Several remotes with different firmware, each in its own XRCRemote")
    func mixedFleet() async throws {
        let world = SimulatedWorld()
        let old = world.add("XRC", firmware: .legacy212)
        let new = world.add("XRC-2B7F", firmware: .v22())
        let first = Harness(world: world)
        let second = Harness(world: world)
        try await first.select(old)
        try await second.select(new)
        let firstEvents = EventRecorder(first.remote.events())
        let secondEvents = EventRecorder(second.remote.events())
        await first.settle()
        old.press()
        new.tap()
        await first.settle()
        await first.advance(.milliseconds(355))   // the end of the tap window, plus the timer grace
        #expect(firstEvents.events == [.buttonPressed])
        #expect(secondEvents.events == [.tap])
        #expect(first.remote.device?.support == .verified)
        #expect(second.remote.device?.capabilities.supports(.eventSequence) == true)
        #expect(firstEvents.received[0].sequence == nil)
        #expect(secondEvents.received[0].sequence?.number == 1)
    }
}
