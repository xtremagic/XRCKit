import Foundation
import Testing
@testable import XRCKit

@Suite("Protocol formats")
struct ProtocolTests {
    @Test("Firmware 2.1.x Event flags: levels and pulses; anything but one byte is rejected")
    func legacyFlags() throws {
        let flags = try #require(LegacyEventFlags(Data([0x0F])))
        #expect(flags.button && flags.magnet && flags.tap && flags.doubleTap)
        let none = try #require(LegacyEventFlags(Data([0xF0])))
        #expect(!none.button && !none.magnet && !none.tap && !none.doubleTap)
        #expect(LegacyEventFlags(Data()) == nil)
        #expect(LegacyEventFlags(Data([1, 0])) == nil)
    }

    @Test("Firmware 2.1.x Update Status: the version follows the 10-byte header")
    func legacyVersion() {
        #expect(LegacyUpdateStatus.version(from: Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0] + Array("2.1.2".utf8))) == "2.1.2")
        #expect(LegacyUpdateStatus.version(from: Data(repeating: 0, count: 10)) == nil)
        #expect(LegacyUpdateStatus.version(from: Data([1, 2])) == nil)
    }

    @Test("Capabilities: version and feature bits; extra bytes accepted, short values rejected")
    func capabilities() throws {
        let record = try #require(CapabilitiesRecord(Data([2, 3, 0x41, 0x02, 0, 0x80, 0xAA])))
        #expect(record.major == 2 && record.minor == 3)
        #expect(record.has(CapabilitiesRecord.button))
        #expect(record.has(CapabilitiesRecord.screenText))
        #expect(record.has(CapabilitiesRecord.gyroscope))
        #expect(!record.has(CapabilitiesRecord.vibration))
        #expect(record.features & 0x8000_0000 != 0)
        #expect(CapabilitiesRecord(Data([2, 2, 0])) == nil)
        #expect(CapabilitiesRecord(record.data) == record)
    }

    @Test("Input State and Input Events records round-trip; short values are rejected")
    func inputRecords() throws {
        let state = InputStateRecord(button: true, magnet: false, sequence: 200, bootID: 0xDEAD_BEEF)
        #expect(InputStateRecord(state.data) == state)
        #expect(InputStateRecord(Data([1, 2, 3])) == nil)
        let event = InputEventRecord(kind: .magnet, state: true, sequence: 7, edgeTime: 123_456, bootID: 42)
        #expect(InputEventRecord(event.data()) == event)
        #expect(InputEventRecord(Data(repeating: 0, count: 10)) == nil)
        // A kind unknown to this version keeps its sequence number.
        let unknown = try #require(InputEventRecord(event.data(rawKind: 9)))
        #expect(unknown.kind == nil)
        #expect(unknown.sequence == 7)
    }

    @Test("Free Haptic: strength in bits 7–6, 20 ms steps, long durations split, never the end marker")
    func freeHaptic() {
        #expect(FreeHapticCodec.encode(level: 2, milliseconds: 200) == Data([0x89]))
        #expect(FreeHapticCodec.encode(level: 1, milliseconds: 20) == Data([0x40]))
        #expect(FreeHapticCodec.encode(level: 3, milliseconds: 1280) == Data([0xFF]))
        #expect(FreeHapticCodec.encode(level: 3, milliseconds: 1500) == Data([0xFF, 0xCA]))
        #expect(FreeHapticCodec.encode(level: 2, milliseconds: 30) == Data([0x81]))   // rounded to 40 ms
        #expect(FreeHapticCodec.encode(level: 2, milliseconds: 29) == Data([0x80]))   // rounded to 20 ms
        for ms in stride(from: 1, through: 2000, by: 7) {
            #expect(!FreeHapticCodec.encode(level: 1, milliseconds: ms).contains(0))
        }
    }

    @Test("Screen text: printable ASCII only, at most 49 bytes, never empty")
    func screenText() {
        #expect(ScreenTextCodec.plain("XRC-1A2B") == Data("XRC-1A2B".utf8))
        #expect(ScreenTextCodec.plain("Éa{S}") == Data(" a S ".utf8))
        #expect(ScreenTextCodec.plain(String(repeating: "x", count: 80)).count == 49)
        #expect(ScreenTextCodec.plain("") == Data([0x20]))
    }

    @Test("Bluetooth SIG identifiers use the base UUID")
    func baseUUID() {
        #expect(GATT.firmwareRevision.uuidString == "00002A26-0000-1000-8000-00805F9B34FB")
        #expect(GATT.deviceInformation.uuidString == "0000180A-0000-1000-8000-00805F9B34FB")
    }
}
