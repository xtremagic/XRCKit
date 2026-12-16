import Foundation

// Byte formats. The only place with bit and byte manipulation.

/// Firmware 2.1.x Event value: one byte, button `0x01`, magnet `0x02`, tap `0x04`, double tap `0x08`.
///
/// Button and magnet are levels: the firmware sets a bit when it reads the input after a change, and
/// starts from 0 at boot whatever the real state is. Tap and double tap are pulses: set, notified, then
/// cleared without a notification. The characteristic has no value until the first change since boot.
struct LegacyEventFlags: Equatable {
    var button: Bool
    var magnet: Bool
    var tap: Bool
    var doubleTap: Bool

    init?(_ data: Data) {
        guard data.count == 1, let byte = data.first else { return nil }
        button = byte & 0x01 != 0
        magnet = byte & 0x02 != 0
        tap = byte & 0x04 != 0
        doubleTap = byte & 0x08 != 0
    }
}

/// Firmware 2.1.x Update Status: state, error, received and expected sizes (UInt32 LE), then the
/// firmware version in UTF-8 without terminator. Only the version is used.
enum LegacyUpdateStatus {
    static func version(from data: Data) -> String? {
        guard data.count > 10 else { return nil }
        let text = String(decoding: data.dropFirst(10), as: UTF8.self)
            .trimmingCharacters(in: .controlCharacters.union(.whitespaces))
        return text.isEmpty ? nil : text
    }
}

/// Protocol 2.2 Capabilities: protocol major and minor version, then feature bits (UInt32 LE). Longer
/// values are accepted; the extra bytes are for later versions.
struct CapabilitiesRecord: Equatable {
    var major: UInt8
    var minor: UInt8
    var features: UInt32

    static let button: UInt32 = 1 << 0
    static let magnet: UInt32 = 1 << 1
    static let tap: UInt32 = 1 << 2
    static let doubleTap: UInt32 = 1 << 3
    static let vibration: UInt32 = 1 << 4
    static let hapticEffects: UInt32 = 1 << 5
    static let screenText: UInt32 = 1 << 6
    static let screenImage: UInt32 = 1 << 7
    static let accelerometer: UInt32 = 1 << 8
    static let gyroscope: UInt32 = 1 << 9
    static let clock: UInt32 = 1 << 10
    static let buttonHeldMarker: UInt32 = 1 << 11
    /// The remote reports exclusive gestures: a double tap is never preceded by a tap for its first touch.
    static let exclusiveTaps: UInt32 = 1 << 12

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 6 else { return nil }
        major = bytes[0]
        minor = bytes[1]
        features = UInt32(littleEndian: bytes, at: 2)
    }

    init(major: UInt8, minor: UInt8, features: UInt32) {
        self.major = major
        self.minor = minor
        self.features = features
    }

    var data: Data { Data([major, minor] + features.littleEndianBytes) }

    func has(_ feature: UInt32) -> Bool { features & feature != 0 }
}

/// Protocol 2.2 Input State: input levels (bit 0 button, bit 1 magnet), the sequence number of the last
/// event, and the boot identifier (UInt32 LE).
struct InputStateRecord: Equatable {
    var button: Bool
    var magnet: Bool
    var sequence: UInt8
    var bootID: UInt32

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 6 else { return nil }
        button = bytes[0] & 0x01 != 0
        magnet = bytes[0] & 0x02 != 0
        sequence = bytes[1]
        bootID = UInt32(littleEndian: bytes, at: 2)
    }

    init(button: Bool, magnet: Bool, sequence: UInt8, bootID: UInt32) {
        self.button = button
        self.magnet = magnet
        self.sequence = sequence
        self.bootID = bootID
    }

    var data: Data {
        Data([(button ? 0x01 : 0) | (magnet ? 0x02 : 0), sequence] + bootID.littleEndianBytes)
    }
}

/// Protocol 2.2 Input Events record: kind, state, sequence number, time of the edge in milliseconds since
/// boot (UInt32 LE), boot identifier (UInt32 LE). Longer values are accepted.
struct InputEventRecord: Equatable {
    enum Kind: UInt8 {
        case button = 0, magnet = 1, tap = 2, doubleTap = 3
    }

    /// `nil` for a kind this version of XRCKit doesn't know: its sequence number still counts.
    var kind: Kind?
    var state: Bool
    var sequence: UInt8
    var edgeTime: UInt32
    var bootID: UInt32

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 11 else { return nil }
        kind = Kind(rawValue: bytes[0])
        state = bytes[1] != 0
        sequence = bytes[2]
        edgeTime = UInt32(littleEndian: bytes, at: 3)
        bootID = UInt32(littleEndian: bytes, at: 7)
    }

    init(kind: Kind?, state: Bool, sequence: UInt8, edgeTime: UInt32 = 0, bootID: UInt32) {
        self.kind = kind
        self.state = state
        self.sequence = sequence
        self.edgeTime = edgeTime
        self.bootID = bootID
    }

    func data(rawKind: UInt8? = nil) -> Data {
        Data([rawKind ?? kind?.rawValue ?? 0xFF, state ? 1 : 0, sequence] + edgeTime.littleEndianBytes + bootID.littleEndianBytes)
    }
}

/// Free Haptic (2.1.x and 2.2): one byte per step, strength in bits 7–6, duration `(bits 5–0) × 20 + 20` ms;
/// `0x00` ends the sequence. The firmware turns the strength bits 0–3 into the drive levels 100, 150, 200
/// and 250 (of 255): there is no silent step. XRCKit uses 1–3.
enum FreeHapticCodec {
    static let step: Duration = .milliseconds(20)
    static let longestStep = 1280

    /// One or more steps of the same strength covering `milliseconds`, rounded to the nearest 20 ms.
    static func encode(level: UInt8, milliseconds: Int) -> Data {
        precondition((1...3).contains(level), "levels 1–3 only")
        var remaining = max(20, (milliseconds + 10) / 20 * 20)
        var bytes: [UInt8] = []
        while remaining > 0 {
            let part = min(longestStep, remaining)
            bytes.append(level << 6 | UInt8(part / 20 - 1))
            remaining -= part
        }
        return Data(bytes)
    }
}

/// Screen Text (2.1.x and 2.2): printable ASCII, at most 49 bytes; `{S}{H}{D}{C}` draw card suits.
enum ScreenTextCodec {
    static let maximumLength = 49

    /// Plain text: characters other than printable ASCII, and braces, are replaced by spaces.
    static func plain(_ text: String) -> Data {
        let bytes = text.unicodeScalars.prefix(maximumLength).map { scalar -> UInt8 in
            (0x20...0x7E).contains(scalar.value) && scalar != "{" && scalar != "}" ? UInt8(scalar.value) : 0x20
        }
        return bytes.isEmpty ? blank : Data(bytes)
    }

    /// A blank screen: one space, which draws nothing (an empty write isn't sent).
    static let blank = Data([0x20])
}

extension UInt32 {
    init(littleEndian bytes: [UInt8], at offset: Int) {
        self = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
    }

    var littleEndianBytes: [UInt8] {
        [UInt8(self & 0xFF), UInt8(self >> 8 & 0xFF), UInt8(self >> 16 & 0xFF), UInt8(self >> 24)]
    }
}

/// Accelerometer and Gyroscope notifications (firmware 2.1.x, unchanged in protocol 2.2): X, Y, Z as
/// IEEE 754 Float32, little-endian, 12 bytes, in the sensor chip's axes. Firmware 2.1.x converts the chip's
/// readings itself: acceleration in g, rotation rate in degrees per second.
enum MotionCodec {
    static let byteCount = 12

    /// The three values, or nil for a value of another size or with a non-finite number.
    static func decode(_ data: Data) -> XRCMotionVector? {
        guard data.count == byteCount else { return nil }
        let bytes = [UInt8](data)
        func float(at offset: Int) -> Double {
            let bits = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
            return Double(Float(bitPattern: bits))
        }
        let vector = XRCMotionVector(x: float(at: 0), y: float(at: 4), z: float(at: 8))
        guard vector.x.isFinite, vector.y.isFinite, vector.z.isFinite else { return nil }
        return vector
    }

    /// The bytes a remote sends for `vector` (simulated remotes).
    static func encode(_ vector: XRCMotionVector) -> Data {
        var data = Data(capacity: byteCount)
        for value in [vector.x, vector.y, vector.z] {
            let bits = Float(value).bitPattern
            data.append(contentsOf: [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24)])
        }
        return data
    }
}
