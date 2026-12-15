import Foundation

/// Public part of the XRC Bluetooth LE protocol (2.2, draft).
enum XRCProtocol {
    /// Advertised by every XRC remote; used for discovery.
    static let service = UUID(uuidString: "C03F7B7D-8435-4E73-9C74-324EA16AC520")!
    static let capabilities = UUID(uuidString: "690890DC-84AD-4F15-825F-0E29ED644C6B")!
    static let button = UUID(uuidString: "89F25788-61A0-42D9-A3B5-0D964DD61C6F")!
    static let vibration = UUID(uuidString: "957B5785-5218-4A38-BF69-B42A903294D8")!
    static let identify = UUID(uuidString: "C1A3D955-375F-4FE9-A75C-AB4ECBA629C5")!

    /// Device Information service (0x180A) and its Firmware Revision String (0x2A26).
    static let deviceInformation = bluetoothBaseUUID(0x180A)
    static let firmwareRevision = bluetoothBaseUUID(0x2A26)

    /// Bit 0 of the advertised service data: the button is held (identification).
    static let buttonHeldMarker: UInt8 = 0x01

    static func bluetoothBaseUUID(_ short: UInt16) -> UUID {
        UUID(uuidString: String(format: "0000%04X-0000-1000-8000-00805F9B34FB", short))!
    }
}

/// Content of the Capabilities characteristic.
struct XRCCapabilities: Equatable {
    var major: UInt8
    var minor: UInt8
    var features: UInt32

    static let buttonFeature: UInt32 = 1 << 0
    static let vibrationFeature: UInt32 = 1 << 1
    static let identifyFeature: UInt32 = 1 << 2

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 6 else { return nil }
        major = bytes[0]
        minor = bytes[1]
        features = UInt32(bytes[2]) | UInt32(bytes[3]) << 8 | UInt32(bytes[4]) << 16 | UInt32(bytes[5]) << 24
    }

    /// Protocol 2.2 or later.
    var isSupported: Bool { major > 2 || (major == 2 && minor >= 2) }

    func has(_ feature: UInt32) -> Bool { features & feature != 0 }
}

/// Content of a Button notification or read: state and sequence number.
struct ButtonReport: Equatable {
    var isPressed: Bool
    var sequence: UInt8

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes[0] <= 1 else { return nil }
        isPressed = bytes[0] == 1
        sequence = bytes[1]
    }

    init(isPressed: Bool, sequence: UInt8) {
        self.isPressed = isPressed
        self.sequence = sequence
    }

    var data: Data { Data([isPressed ? 1 : 0, sequence]) }
}

extension XRCVibration {
    /// Wire format: strength (1...3), duration in ms (UInt16, little endian).
    var encoded: Data {
        let level: UInt8 = switch strength {
        case .light: 1
        case .medium: 2
        case .strong: 3
        }
        let ms = UInt16(clamping: milliseconds)
        return Data([level, UInt8(ms & 0xFF), UInt8(ms >> 8)])
    }
}
