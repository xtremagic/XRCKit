import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

// XRCKitTesting encodes the remote's side of the protocol on its own, from the firmware source; XRCKit
// decodes it with its own codecs. The two were written separately: these tests check that they agree on
// the values the firmware defines, so that neither validates itself.
@Suite("Virtual firmware and XRCKit agree")
struct VirtualFirmwareReferenceTests {
    @Test("Attribute identifiers")
    func identifiers() {
        #expect(FirmwareAttribute.event == GATT.event)
        #expect(FirmwareAttribute.hapticSequence == GATT.hapticSequence)
        #expect(FirmwareAttribute.playHaptic == GATT.playHaptic)
        #expect(FirmwareAttribute.gyroscope == GATT.gyroscope)
        #expect(FirmwareAttribute.accelerometer == GATT.accelerometer)
        #expect(FirmwareAttribute.freeHaptic == GATT.freeHaptic)
        #expect(FirmwareAttribute.screenText == GATT.screenText)
        #expect(FirmwareAttribute.screenImage == GATT.screenImage)
        #expect(FirmwareAttribute.updateStatus == GATT.updateStatus)
        #expect(FirmwareAttribute.capabilities == GATT.capabilities)
        #expect(FirmwareAttribute.inputState == GATT.inputState)
        #expect(FirmwareAttribute.inputEvents == GATT.inputEvents)
        #expect(FirmwareAttribute.clock == GATT.clock)
        #expect(FirmwareAttribute.firmwareRevision == GATT.firmwareRevision)
    }

    @Test("Sensor values: three Float32 in the chip's axes, which are the remote's")
    func sensorValues() throws {
        let data = SensorValue.encode(remoteX: 0.5, y: -0.25, z: 1)
        #expect(data.count == 12)
        let bytes = [UInt8](data)
        var chip: [Float] = []
        for index in 0..<3 {
            var bits = UInt32(bytes[index * 4])
            bits |= UInt32(bytes[index * 4 + 1]) << 8
            bits |= UInt32(bytes[index * 4 + 2]) << 16
            bits |= UInt32(bytes[index * 4 + 3]) << 24
            chip.append(Float(bitPattern: bits))
        }
        #expect(chip == [0.5, -0.25, 1])
        let decoded = try #require(MotionCodec.decode(data))
        #expect(MotionAxes.remoteAxes(from: decoded) == XRCMotionVector(x: 0.5, y: -0.25, z: 1))
    }

    @Test("Free Haptic bytes: what XRCKit writes, the virtual firmware plays for the same lengths")
    func freeHaptic() {
        let bytes = FreeHapticCodec.bytes(level: 3, milliseconds: 1500) + FreeHapticCodec.bytes(level: 1, milliseconds: 40)
        let steps = FreeHapticBytes.steps(Data(bytes))
        #expect(steps == [.init(strength: 3, duration: .milliseconds(1280)), .init(strength: 3, duration: .milliseconds(220)),
                          .init(strength: 1, duration: .milliseconds(40))])
    }

    @Test("Protocol 2.2 records")
    func records() throws {
        let state = try #require(InputStateRecord(DraftRecord.inputState(button: true, magnet: false, sequence: 7, bootID: 0x01020304)))
        #expect(state.button && !state.magnet && state.sequence == 7 && state.bootID == 0x01020304)
        let event = try #require(InputEventRecord(DraftRecord.inputEvent(kind: DraftRecord.doubleTapKind, state: true, sequence: 9,
                                                                          edgeTime: 1234, bootID: 5)))
        #expect(event.kind == .doubleTap && event.sequence == 9 && event.edgeTime == 1234 && event.bootID == 5)
        let capabilities = try #require(CapabilitiesRecord(DraftRecord.capabilities(major: 2, minor: 2, features: 1 << 7)))
        #expect(capabilities.major == 2 && capabilities.minor == 2 && capabilities.features == 1 << 7)
    }

    @Test("Feature bits of the experimental profile")
    func featureBits() {
        #expect(XRCVirtualFirmware.bit(of: .screenText) == CapabilitiesRecord.screenText)
        #expect(XRCVirtualFirmware.bit(of: .screenImage) == CapabilitiesRecord.screenImage)
        #expect(XRCVirtualFirmware.bit(of: .vibrationPauses) == CapabilitiesRecord.vibrationPauses)
    }
}
