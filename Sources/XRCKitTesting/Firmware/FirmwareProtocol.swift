import Foundation

// The virtual remote's side of the Bluetooth protocol, written from the firmware source (2.1.2) and the
// protocol 2.2 draft, not from XRCKit's own codecs: the simulator checks XRCKit against these values
// instead of agreeing with it by construction.

/// Attribute identifiers, as declared by the firmware (`BLE.cpp`) and the protocol 2.2 draft.
enum FirmwareAttribute {
    static let event = UUID(uuidString: "75ba2372-65f1-4f66-ae00-09b8fe776fa8")!
    static let led = UUID(uuidString: "88100a4d-1f98-4ab7-9151-8b3ffb990168")!
    static let hapticSequence = UUID(uuidString: "0a94da70-e530-41b6-ae23-de3a046a7020")!
    static let playHaptic = UUID(uuidString: "8625702c-1d4e-47e2-b768-a05adb78f851")!
    static let gyroscope = UUID(uuidString: "4089e2a5-b17a-4d1c-a8a0-8c0443b48679")!
    static let accelerometer = UUID(uuidString: "7b39663f-eff6-4d84-9b9d-cefd969e043a")!
    static let freeHaptic = UUID(uuidString: "de737228-4d5c-466d-95b9-4a5880955442")!
    static let screenText = UUID(uuidString: "5d963982-22a3-4be7-8bcf-1f15deac4d43")!
    static let screenImage = UUID(uuidString: "1550a812-5f35-4b89-a21f-6ad4235e2190")!
    static let updateStatus = UUID(uuidString: "607a91aa-cfc5-4b48-b6a2-1e886ed00565")!
    // Protocol 2.2 draft.
    static let capabilities = UUID(uuidString: "690890dc-84ad-4f15-825f-0e29ed644c6b")!
    static let inputState = UUID(uuidString: "690a37b8-5609-4399-af3e-41ef4c6540b4")!
    static let inputEvents = UUID(uuidString: "cf5e19ca-cd30-4937-8cad-9591894c5800")!
    static let clock = UUID(uuidString: "d10ff9cf-fac7-48d4-88ff-d3f29a7dff13")!
    /// Device Information › Firmware Revision String (Bluetooth SIG `0x2A26`).
    static let firmwareRevision = UUID(uuidString: "00002a26-0000-1000-8000-00805f9b34fb")!
}

/// Firmware 2.1.x Event value: one byte of flags (`main.cpp`). Button and magnet are states; tap and
/// double tap are set for one notification, then cleared without one.
enum LegacyFlag {
    static let button: UInt8 = 0x01
    static let magnet: UInt8 = 0x02
    static let tap: UInt8 = 0x04
    static let doubleTap: UInt8 = 0x08
}

/// Protocol 2.2 draft records.
enum DraftRecord {
    /// Capabilities: major, minor, features (UInt32 little-endian).
    static func capabilities(major: UInt8, minor: UInt8, features: UInt32) -> Data {
        Data([major, minor] + littleEndian(features))
    }

    /// Input State: flags (button, magnet), last sequence number, boot identifier (UInt32 LE).
    static func inputState(button: Bool, magnet: Bool, sequence: UInt8, bootID: UInt32) -> Data {
        Data([(button ? 0x01 : 0) | (magnet ? 0x02 : 0), sequence] + littleEndian(bootID))
    }

    /// Input Events: kind (button 0, magnet 1, tap 2, double tap 3), state, sequence number, edge time in
    /// milliseconds since boot (UInt32 LE), boot identifier (UInt32 LE).
    static func inputEvent(kind: UInt8, state: Bool, sequence: UInt8, edgeTime: UInt32, bootID: UInt32) -> Data {
        Data([kind, state ? 1 : 0, sequence] + littleEndian(edgeTime) + littleEndian(bootID))
    }

    static let buttonKind: UInt8 = 0
    static let magnetKind: UInt8 = 1
    static let tapKind: UInt8 = 2
    static let doubleTapKind: UInt8 = 3

    static func littleEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24)]
    }
}

/// Accelerometer and Gyroscope values (`BLE.cpp`, `notify_accel`, `notify_gyro`): three Float32
/// little-endian, in the sensor chip's axes. The chip's X points to the remote's left, Y to its top, Z out
/// of its back (measured on the remote, 2026-09-29): the remote's X and Z are the chip's, negated.
enum SensorValue {
    static func encode(remoteX x: Double, y: Double, z: Double) -> Data {
        var data = Data(capacity: 12)
        for value in [-x, y, -z] {
            let bits = Float(value).bitPattern
            data.append(contentsOf: [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)])
        }
        return data
    }
}

/// Free Haptic (`main.cpp`, `playFreeHaptic`): one byte per step, strength in bits 7–6, duration
/// `(bits 5–0) × 20 + 20` ms; a zero byte ends the list. After the last step the firmware plays 20 ms more
/// at the lowest level.
enum FreeHapticBytes {
    static let finalStep: Duration = .milliseconds(20)
    /// The firmware's message holds 50 bytes (`BleMessage.param1`).
    static let maximumLength = 50

    static func steps(_ data: Data) -> [XRCVirtualHapticPlayback.Step] {
        var steps: [XRCVirtualHapticPlayback.Step] = []
        for byte in data {
            if byte == 0 { break }
            steps.append(.init(strength: Int(byte >> 6), duration: .milliseconds(Int(byte & 0x3F) * 20 + 20)))
        }
        return steps
    }
}

/// Haptic Sequence (`BLE.cpp`): up to 8 bytes copied into the DRV2605L sequencer over the previous ones.
/// A byte from 1 to 123 is a library effect, a byte with bit 7 set is a wait of `(byte − 128) × 10` ms, 0
/// ends the sequence.
enum EffectSequenceBytes {
    /// The lengths TI's DRV2605L datasheet gives: only the 750 ms and 1000 ms alerts have one. Kept here,
    /// apart from XRCKit's own table, so that the virtual firmware doesn't take its lengths from the code
    /// it tests.
    static let documentedDurations: [Int: Duration] = [15: .milliseconds(750), 16: .milliseconds(1000)]

    static func slots(_ bytes: Data) -> [XRCVirtualHapticPlayback.Slot] {
        var slots: [XRCVirtualHapticPlayback.Slot] = []
        for byte in bytes {
            if byte == 0 { break }
            if byte & 0x80 != 0 {
                slots.append(.wait(.milliseconds(Int(byte & 0x7F) * 10)))
            } else {
                slots.append(.effect(Int(byte)))
            }
        }
        return slots
    }
}
