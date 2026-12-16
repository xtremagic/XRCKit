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
    /// Free Haptic strength 0 is silent and sequences end silently: vibration patterns may hold pauses.
    static let vibrationPauses: UInt32 = 1 << 13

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

/// Free Haptic (2.1.x and 2.2): 1 to 50 bytes, one per step: strength in bits 7–6, duration
/// `(bits 5–0) × 20 + 20` ms. A `0x00` byte ends the sequence early, so it is never written.
///
/// Firmware 2.1.x drives the motor at `strength × 50 + 100` of 255: 100, 150, 200 and 250. Strength 0 is a
/// weak vibration, not a silence, and every sequence ends with an extra 20 ms step at strength 0. XRCKit
/// writes strength 0 only to a remote that announces silent pauses (protocol 2.2, Capabilities bit 13).
enum FreeHapticCodec {
    static let resolution = 20
    static let longestByte = 1280
    static let maximumBytes = 50
    /// The shortest pause: a 20 ms pause would be the byte `0x00`, which ends the sequence.
    static let shortestPause = 40
    /// The step firmware without silent pauses adds after the last one.
    static let finalPulse = 20

    /// The bytes of one step: level 0 (a silent pause) or 1–3, for `milliseconds`, a multiple of 20 from
    /// 20 ms (40 ms for level 0). Long steps take several bytes; a pause is never split into a 20 ms piece.
    static func bytes(level: UInt8, milliseconds: Int) -> [UInt8] {
        precondition(level <= 3 && milliseconds % resolution == 0, "level 0–3, multiples of 20 ms")
        precondition(milliseconds >= (level == 0 ? shortestPause : resolution), "step too short")
        var remaining = milliseconds
        var bytes: [UInt8] = []
        while remaining > 0 {
            var part = min(longestByte, remaining)
            if level == 0, remaining - part == resolution { part -= resolution }
            bytes.append(level << 6 | UInt8(part / resolution - 1))
            remaining -= part
        }
        return bytes
    }

    /// The number of bytes a step of `milliseconds` takes: one per started 1.28 s.
    static func byteCount(milliseconds: Int) -> Int {
        (milliseconds + longestByte - 1) / longestByte
    }

    /// The last check before a write, whatever built the bytes: 1–50 bytes, no `0x00`, and strength 0 only
    /// for a remote whose strength 0 is silent.
    static func check(_ data: Data, allowsSilentSteps: Bool) throws(XRCError) {
        guard (1...maximumBytes).contains(data.count) else {
            throw .invalidArgument("a vibration pattern takes 1 to 50 bytes, not \(data.count)")
        }
        guard !data.contains(0) else {
            throw .invalidArgument("the byte 0 would end the vibration pattern early")
        }
        guard allowsSilentSteps || data.allSatisfy({ $0 >> 6 != 0 }) else {
            throw .unsupported(.vibrationPauses)
        }
    }

    /// The steps of a value, in the order played (simulated remotes and tests).
    static func decode(_ data: Data) -> [(level: UInt8, milliseconds: Int)] {
        data.prefix { $0 != 0 }.map { ($0 >> 6, Int($0 & 0x3F) * resolution + resolution) }
    }
}

/// Haptic Sequence (2.1.x and 2.2): the 8 slots of the haptic chip's sequencer (Texas Instruments DRV2605L,
/// LRA library). Play Haptic (`0x01`) plays them.
///
/// Two kinds of values share these bytes and must not be confused:
/// - effect identifiers, the library's effect numbers 1–123 (``XRCHapticEffect``);
/// - protocol bytes: `0` ends the sequence (and pads it to 8 bytes), and bit 7 set is a wait of
///   `(byte − 128) × 10` ms.
///
/// Effect 118 plays until it is stopped, and no firmware so far can stop it: firmware 2.1.x waits for the end
/// of a sequence with no time limit, so the remote would stop handling Bluetooth and its inputs, motor on,
/// until it loses power. 124–127 aren't effects. XRCKit never writes them, whatever built the sequence.
/// Firmware 2.1.x keeps the bytes of an earlier, longer write: XRCKit always writes 8 bytes.
enum HapticSequenceCodec {
    static let slotCount = 8
    static let waitResolution = 10
    static let longestWait = 1270

    /// True for the effect identifiers XRCKit never sends: 118 and 124–127.
    static func isForbiddenEffect(_ byte: UInt8) -> Bool {
        byte == 118 || (124...127).contains(byte)
    }

    static func encode(_ steps: [XRCHapticEffectStep]) -> Data {
        var bytes = steps.map(\.byte)
        bytes += Array(repeating: 0, count: max(0, slotCount - bytes.count))
        return Data(bytes)
    }

    /// The last check before a write, whatever built the bytes: 8 bytes; before the first `0`, only effects
    /// 1–123 other than 118, and waits; after it, only `0`; at least one effect.
    static func check(_ data: Data) throws(XRCError) {
        guard data.count == slotCount else {
            throw .invalidArgument("a haptic sequence takes exactly 8 bytes, not \(data.count)")
        }
        let bytes = [UInt8](data)
        let end = bytes.firstIndex(of: 0) ?? slotCount
        guard bytes[end...].allSatisfy({ $0 == 0 }) else {
            throw .invalidArgument("only 0 may follow the end of a haptic sequence")
        }
        var effects = 0
        for byte in bytes[..<end] where byte & 0x80 == 0 {
            if byte == 118 {
                throw .invalidArgument("effect 118 plays until it is stopped and the remote can't stop it")
            }
            guard byte <= 123 else { throw .invalidArgument("\(byte) isn't an effect of the library") }
            effects += 1
        }
        guard effects > 0 else { throw .invalidArgument("a haptic sequence needs at least one effect") }
    }

    /// The steps of a value, before its end (simulated remotes and tests); `nil` if it holds a byte that
    /// isn't an effect XRCKit offers.
    static func decode(_ data: Data) -> [XRCHapticEffectStep]? {
        var steps: [XRCHapticEffectStep] = []
        for byte in data.prefix(while: { $0 != 0 }) {
            if byte & 0x80 != 0 {
                steps.append(.wait(.milliseconds(Int(byte & 0x7F) * waitResolution)))
            } else {
                guard let effect = try? XRCHapticEffect(number: Int(byte)) else { return nil }
                steps.append(.effect(effect))
            }
        }
        return steps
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

/// Screen Image (firmware 2.1.1 and later, unchanged in protocol 2.2): a 1024-byte XBM bitmap written in
/// pieces. The remote appends each write to a 1024-byte buffer and draws the image once the buffer is full,
/// then starts over. An empty write starts over at once; so does a disconnection. A write that would overflow
/// the buffer is dropped and starts over, without an error. Nothing is notified, drawn or not.
enum ScreenImageCodec {
    /// The empty write that discards an incomplete buffer.
    static let reset = Data()

    /// The writes for one image: the reset if asked, then the bitmap in order, `packetLength` bytes at most.
    static func packets(_ bitmap: Data, packetLength: Int, reset: Bool) -> [Data] {
        precondition(packetLength > 0)
        var packets: [Data] = reset ? [Self.reset] : []
        var start = bitmap.startIndex
        while start < bitmap.endIndex {
            let end = min(start + packetLength, bitmap.endIndex)
            packets.append(bitmap.subdata(in: start..<end))
            start = end
        }
        return packets
    }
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
