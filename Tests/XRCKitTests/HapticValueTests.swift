import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@Suite("Haptic values")
struct HapticValueTests {
    private func ms(_ value: Int) -> Duration { .milliseconds(value) }

    // MARK: Effects

    @Test("Effect numbers: exactly 1–123 without 118; 0, 118, 124–127 and the waits are refused")
    func effectNumbers() throws {
        var accepted: [Int] = []
        for number in -1...256 {
            if let effect = try? XRCHapticEffect(number: number) {
                accepted.append(number)
                #expect(effect.number == number)
            }
        }
        #expect(accepted == Array(1...117) + Array(119...123))
        #expect(XRCHapticEffect.all.map(\.number) == accepted)
        #expect(throws: XRCError.invalidArgument("effect 118 plays until it is stopped and the remote can't stop it")) {
            try XRCHapticEffect(number: 118)
        }
        #expect(throws: XRCError.invalidArgument("0 isn't an effect: it ends a sequence")) { try XRCHapticEffect(number: 0) }
        #expect(throws: XRCError.invalidArgument("124 isn't an effect of the library")) { try XRCHapticEffect(number: 124) }
        #expect(throws: XRCError.invalidArgument("200 is a wait, not an effect: use XRCHapticEffectStep.wait(_:)")) {
            try XRCHapticEffect(number: 200)
        }
    }

    @Test("Names, categories and documented lengths follow the TI datasheet")
    func effectNames() {
        #expect(XRCHapticEffect.strongClick.name == "Strong Click 100%")
        #expect(XRCHapticEffect.tripleClick.name == "Triple Click 100%")
        #expect(XRCHapticEffect.alert1000ms.name == "1000 ms Alert 100%")
        #expect(XRCHapticEffect.buzz.name == "Buzz 1 100%")
        #expect(XRCHapticEffect.rampUpShort.name == "Transition Ramp Up Short Smooth 1, 0 to 100%")
        #expect(XRCHapticEffect.rampDownShort.name == "Transition Ramp Down Short Smooth 1, 100 to 0%")
        #expect(XRCHapticEffect.smoothHum.name == "Smooth Hum 1 50%")
        #expect(XRCHapticEffect.all.last?.name == "Smooth Hum 5 10%")
        #expect(!XRCHapticEffect.all.contains { $0.name.contains("Programmatic") })
        #expect(XRCHapticEffect.alert750ms.documentedDuration == .milliseconds(750))
        #expect(XRCHapticEffect.alert1000ms.documentedDuration == .milliseconds(1000))
        #expect(XRCHapticEffect.all.filter { $0.documentedDuration != nil }.count == 2)
        let categories = Dictionary(grouping: XRCHapticEffect.all, by: \.category).mapValues(\.count)
        #expect(categories == [.clicks: 42, .buzzes: 9, .pulses: 6, .transitions: 12, .ramps: 48, .hums: 5])
        #expect(Set(XRCHapticEffect.all.map(\.name)).count == 122)
    }

    // MARK: Vibration steps

    @Test("Vibration patterns: durations, pauses, a vibration at least, 50 slots at most")
    func vibrationPatterns() throws {
        _ = try XRCHapticPattern([.vibrate(.light, for: ms(20))])
        _ = try XRCHapticPattern([.vibrate(for: ms(100)), .pause(ms(40)), .vibrate(.strong, for: ms(60))])
        let errors: [([XRCHapticStep], String)] = [
            ([.vibrate(for: ms(30))], "a vibration must be a multiple of 20 ms: 30 ms isn't (20 or 40 ms would be)"),
            ([.vibrate(for: .zero)], "a vibration lasts at least 20 ms"),
            ([.vibrate(for: ms(-20))], "a vibration must be a whole number of milliseconds"),
            ([.vibrate(for: .microseconds(20_500))], "a vibration must be a whole number of milliseconds"),
            ([.vibrate(for: ms(100)), .pause(ms(20))], "a pause lasts at least 40 ms"),
            ([.vibrate(for: ms(100)), .pause(ms(50))], "a pause must be a multiple of 20 ms: 50 ms isn't (40 or 60 ms would be)"),
            ([.pause(ms(100))], "a vibration pattern needs at least one vibration"),
            ([], "a vibration pattern needs at least one vibration"),
        ]
        for (steps, message) in errors {
            #expect(throws: XRCError.invalidArgument(message)) { try XRCHapticPattern(steps) }
        }
        // 50 slots: one per started 1.28 s.
        _ = try XRCHapticPattern(Array(repeating: .vibrate(for: ms(1280)), count: 50))
        _ = try XRCHapticPattern([.vibrate(for: .milliseconds(64_000))])
        // Durations built from a Double are accepted when they are within 1 µs of a whole millisecond.
        #expect(Duration.seconds(1.2) != .milliseconds(1200))
        #expect(try XRCVibration(duration: .seconds(1.2)).duration == .milliseconds(1200))
        #expect(try XRCHapticPattern([.vibrate(for: .seconds(1.2))]).duration == .nominal(.milliseconds(1200)))
        #expect(throws: XRCError.self) { try XRCVibration(duration: .microseconds(1_199_998)) }
        #expect(XRCHapticStep.vibrate(for: ms(1300)).slotCount == 2)
        #expect(throws: XRCError.invalidArgument("the pattern takes 51 slots; the remote takes at most 50 (one per started 1.28 s of each step)")) {
            try XRCHapticPattern(Array(repeating: .vibrate(for: ms(20)), count: 51))
        }
        #expect(throws: XRCError.self) { try XRCHapticPattern([.vibrate(for: .milliseconds(64_020))]) }
    }

    @Test("Effect patterns: 1 to 8 steps, an effect at least, waits of 10 ms to 1.27 s")
    func effectPatterns() throws {
        _ = try XRCHapticPattern(effects: [.effect(.strongClick)])
        _ = try XRCHapticPattern(effects: Array(repeating: .effect(.sharpTick), count: 8))
        _ = try XRCHapticPattern(effects: [.wait(ms(10)), .effect(.buzz), .wait(ms(1270))])
        let errors: [([XRCHapticEffectStep], String)] = [
            ([], "an effect pattern needs at least one effect"),
            ([.wait(ms(100))], "an effect pattern needs at least one effect"),
            (Array(repeating: .effect(.sharpTick), count: 9), "an effect pattern holds at most 8 steps, waits included, not 9"),
            ([.effect(.buzz), .wait(ms(15))], "a wait must be a multiple of 10 ms: 15 ms isn't (10 or 20 ms would be)"),
            ([.effect(.buzz), .wait(.zero)], "a wait lasts from 10 ms to 1.27 s"),
            ([.effect(.buzz), .wait(ms(1280))], "a wait lasts from 10 ms to 1.27 s"),
        ]
        for (steps, message) in errors {
            #expect(throws: XRCError.invalidArgument(message)) { try XRCHapticPattern(effects: steps) }
        }
    }

    @Test("Durations: nominal for vibration steps and documented effects, a lower bound otherwise")
    func durations() throws {
        #expect(try XRCHapticPattern([.vibrate(for: ms(100)), .pause(ms(40)), .vibrate(for: ms(60))]).duration == .nominal(ms(200)))
        #expect(try XRCHapticPattern(effects: [.effect(.alert750ms), .wait(ms(100))]).duration == .nominal(ms(850)))
        let unknown = try XRCHapticPattern(effects: [.effect(.strongClick), .wait(ms(120)), .effect(.strongClick)])
        #expect(unknown.duration == .atLeast(ms(120)))
        #expect(!unknown.duration.isKnown)
        #expect(unknown.duration.minimum == ms(120))
        #expect(unknown.duration.description == "at least 120 ms")
        #expect(XRCHapticPattern(.long).duration == .nominal(ms(600)))
    }

    @Test("A vibration is written exactly as requested; only the end pulse is added to its expected duration",
          arguments: [(100, [0xC4]), (200, [0xC9]), (320, [0xCF]), (500, [0xD8]), (640, [0xDF]), (1000, [0xF1]),
                      (2000, [0xFF, 0xE3])] as [(Int, [UInt8])])
    @MainActor
    func vibrationTiming(requested: Int, bytes: [UInt8]) throws {
        let vibration = try XRCVibration(strength: .strong, duration: ms(requested))
        let rendering = XRCHapticPattern.Rendering.vibration([.vibrate(.strong, for: vibration.duration)])
        let writes = try XRCHaptics.writes(for: rendering, allowsSilentSteps: false)
        #expect(writes.map(\.data) == [Data(bytes)])
        // What the firmware decodes: (bits 5–0) × 20 + 20 ms per byte.
        #expect(FreeHapticCodec.decode(Data(bytes)).reduce(0) { $0 + $1.milliseconds } == requested)
        #expect(XRCHaptics.expectedDuration(of: rendering, finalPulse: ms(20)) == .nominal(ms(requested + 20)))
        #expect(XRCHaptics.expectedDuration(of: rendering, finalPulse: nil) == .nominal(ms(requested)))
    }

    @Test("Vibration durations: multiples of 20 ms from 20 ms to 2 s, never rounded unless asked")
    func vibrationDurations() throws {
        #expect(throws: XRCError.invalidArgument("a vibration must be a multiple of 20 ms: 50 ms isn't (40 or 60 ms would be)")) {
            try XRCVibration(duration: ms(50))
        }
        #expect(XRCVibration.playableDuration(nearestTo: ms(50)) == ms(60))
        #expect(XRCVibration.playableDuration(nearestTo: ms(2010)) == ms(2000))
        #expect(throws: XRCError.invalidArgument("duration must be between 20 ms and 2 s")) {
            try XRCVibration(duration: ms(2020))
        }
        // The strength only changes the top two bits: 640 ms is 0x1F for every strength.
        #expect(FreeHapticCodec.bytes(level: XRCVibration.Strength.light.level, milliseconds: 640) == [0x5F])
        #expect(FreeHapticCodec.bytes(level: XRCVibration.Strength.medium.level, milliseconds: 640) == [0x9F])
        #expect(FreeHapticCodec.bytes(level: XRCVibration.Strength.strong.level, milliseconds: 640) == [0xDF])
    }

    // MARK: Codecs

    @Test("Free Haptic check: 1–50 bytes, never 0, strength 0 only with silent pauses")
    func freeHapticCheck() throws {
        try FreeHapticCodec.check(Data([0x40]), allowsSilentSteps: false)
        try FreeHapticCodec.check(Data(repeating: 0xFF, count: 50), allowsSilentSteps: false)
        #expect(throws: XRCError.self) { try FreeHapticCodec.check(Data(), allowsSilentSteps: true) }
        #expect(throws: XRCError.self) { try FreeHapticCodec.check(Data(repeating: 0xFF, count: 51), allowsSilentSteps: true) }
        #expect(throws: XRCError.self) { try FreeHapticCodec.check(Data([0x40, 0x00, 0x40]), allowsSilentSteps: true) }
        #expect(throws: XRCError.unsupported(.vibrationPauses)) { try FreeHapticCodec.check(Data([0x40, 0x01, 0x40]), allowsSilentSteps: false) }
        try FreeHapticCodec.check(Data([0x40, 0x01, 0x40]), allowsSilentSteps: true)
    }

    @Test("Haptic Sequence check: exactly the forbidden effect bytes 118 and 124–127 are refused")
    func sequenceCheckEveryByte() {
        var refused: [UInt8] = []
        for byte in UInt8.min...UInt8.max {
            let data = Data([1, byte, 0, 0, 0, 0, 0, 0])
            do throws(XRCError) { try HapticSequenceCodec.check(data) } catch { refused.append(byte) }
            #expect(HapticSequenceCodec.isForbiddenEffect(byte) == (byte == 118 || (124...127).contains(byte)))
        }
        #expect(refused == [118, 124, 125, 126, 127])
    }

    @Test("Haptic Sequence check: 8 bytes, zeros after the end, an effect at least")
    func sequenceCheckShape() throws {
        try HapticSequenceCodec.check(Data([1, 0x8A, 1, 0, 0, 0, 0, 0]))
        for bad in [Data([1, 0, 0, 0, 0, 0, 0]), Data(repeating: 1, count: 9), Data([1, 0, 1, 0, 0, 0, 0, 0]),
                    Data([0x8A, 0, 0, 0, 0, 0, 0, 0]), Data(repeating: 0, count: 8), Data([118, 0, 0, 0, 0, 0, 0, 0])] {
            #expect(throws: XRCError.self) { try HapticSequenceCodec.check(bad) }
        }
        let steps: [XRCHapticEffectStep] = [.effect(.strongClick), .wait(ms(120)), .effect(.strongClick60)]
        #expect(HapticSequenceCodec.encode(steps) == Data([1, 0x8C, 2, 0, 0, 0, 0, 0]))
        #expect(HapticSequenceCodec.decode(HapticSequenceCodec.encode(steps)) == steps)
        #expect(HapticSequenceCodec.decode(Data([118, 0, 0, 0, 0, 0, 0, 0])) == nil)
    }

    // MARK: Predefined patterns

    @Test("Predefined patterns: 15, valid, named, and the validated presets' bytes are kept")
    func predefined() throws {
        let all = XRCHapticPattern.predefined
        #expect(all.count == 15)
        #expect(Set(all.compactMap(\.name)).count == 15)
        for pattern in all {
            let steps = try #require(pattern.steps)
            let effects = try #require(pattern.effectSteps)
            _ = try XRCHapticPattern(steps)
            _ = try XRCHapticPattern(effects: effects)
            try HapticSequenceCodec.check(HapticSequenceCodec.encode(effects))
        }
        // The byte sequences of the patterns validated on an XRC (2026-11-13) are unchanged.
        let validated: [(XRCHapticPattern, [UInt8])] = [
            (.discreetTap, [6]), (.softClick, [7]), (.confirmation, [1]), (.doublePulse, [10]), (.triplePulse, [12]),
            (.warning, [52]), (.success, [86, 1]), (.error, [47, 0x8A, 47]), (.secretSignal, [30]),
            (.countdown, [24, 0xA8, 24, 0xA8, 24, 0xA8, 1]), (.heartbeat, [1, 0x8C, 2, 0xB2, 1, 0x8C, 2]),
            (.softHeartbeat, [3, 0x8C, 9, 0xB2, 3, 0x8C, 9]),
        ]
        for (pattern, bytes) in validated {
            let encoded = HapticSequenceCodec.encode(try #require(pattern.effectSteps))
            #expect(encoded == Data(bytes + Array(repeating: 0, count: 8 - bytes.count)), "\(pattern.name ?? "")")
        }
        // Pulses prefer vibration steps, whose length is known; the others prefer library effects.
        #expect(XRCHapticPattern.shortPulse.steps == [.vibrate(.medium, for: ms(80))])
        #expect(XRCHapticPattern.longPulse.steps == [.vibrate(.strong, for: ms(600))])
        #expect(XRCHapticPattern.shortPulse.duration == .nominal(ms(80)))
        #expect(XRCHapticPattern.confirmation.duration == .atLeast(.zero))
        let withoutPauses = all.filter { !$0.hasPauses }.compactMap(\.name)
        #expect(withoutPauses == ["Confirmation", "Success", "Warning", "Short Pulse", "Long Pulse", "Discreet Tap", "Soft Click"])
    }
}
