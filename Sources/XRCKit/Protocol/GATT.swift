import Foundation

/// The Bluetooth LE attributes XRCKit uses, for every protocol generation it supports.
///
/// Firmware 2.1.x: the main service with Event and the command characteristics, and the update service,
/// whose Status characteristic is the only place that firmware reports its version (2.1.1 and later).
/// Protocol 2.2 (revised on 2026-12-15, not implemented by any firmware yet): the same service and command
/// characteristics, plus Device Information, Capabilities, Input State, Input Events and Clock.
enum GATT {
    /// Advertised by every XRC remote; used for discovery.
    static let service = UUID(uuidString: "C03F7B7D-8435-4E73-9C74-324EA16AC520")!

    // Command characteristics, shared by 2.1.x and 2.2.
    /// Free Haptic: up to 50 steps of strength and duration (write).
    static let freeHaptic = UUID(uuidString: "DE737228-4D5C-466D-95B9-4A5880955442")!
    /// Haptic Sequence: 8 effect or wait bytes of the haptic chip's library (write).
    static let hapticSequence = UUID(uuidString: "0A94DA70-E530-41B6-AE23-DE3A046A7020")!
    /// Play Haptic: plays the Haptic Sequence (write), reports the end of a playback (notify).
    static let playHaptic = UUID(uuidString: "8625702C-1D4E-47E2-B768-A05ADB78F851")!
    /// Screen Text: ASCII text with suit tokens (write).
    static let screenText = UUID(uuidString: "5D963982-22A3-4BE7-8BCF-1F15DEAC4D43")!
    /// Screen Image: 1024-byte 128×64 bitmap in chunks (write).
    static let screenImage = UUID(uuidString: "1550A812-5F35-4B89-A21F-6AD4235E2190")!
    /// Accelerometer: X, Y, Z as Float32, in g (notify).
    static let accelerometer = UUID(uuidString: "7B39663F-EFF6-4D84-9B9D-CEFD969E043A")!
    /// Gyroscope: X, Y, Z as Float32, in degrees per second (notify).
    static let gyroscope = UUID(uuidString: "4089E2A5-B17A-4D1C-A8A0-8C0443B48679")!

    // Firmware 2.1.x.
    /// Event: one byte of flags, button and magnet states, tap and double-tap pulses (read, notify).
    static let event = UUID(uuidString: "75BA2372-65F1-4F66-AE00-09B8FE776FA8")!
    /// Status of the update service: XRCKit only reads it, for the firmware version.
    static let updateStatus = UUID(uuidString: "607A91AA-CFC5-4B48-B6A2-1E886ED00565")!

    // Protocol 2.2.
    static let capabilities = UUID(uuidString: "690890DC-84AD-4F15-825F-0E29ED644C6B")!
    /// Input State: current inputs, last sequence number and boot identifier (read).
    static let inputState = UUID(uuidString: "690A37B8-5609-4399-AF3E-41EF4C6540B4")!
    /// Input Events: one record per physical event (notify).
    static let inputEvents = UUID(uuidString: "CF5E19CA-CD30-4937-8CAD-9591894C5800")!
    /// Clock: the remote's boot identifier and time, for event timestamps (read).
    static let clock = UUID(uuidString: "D10FF9CF-FAC7-48D4-88FF-D3F29A7DFF13")!

    /// Device Information service (0x180A) and its Firmware Revision String (0x2A26).
    static let deviceInformation = bluetoothBaseUUID(0x180A)
    static let firmwareRevision = bluetoothBaseUUID(0x2A26)

    /// Bit 0 of the advertised service data: the button is held (protocol 2.2).
    static let buttonHeldMarker: UInt8 = 0x01

    static func bluetoothBaseUUID(_ short: UInt16) -> UUID {
        UUID(uuidString: String(format: "0000%04X-0000-1000-8000-00805F9B34FB", short))!
    }
}
