import Foundation
import Testing
import XRCKit
@testable import XRCDemo

/// The experimental rotation detector on synthetic gyroscope readings: about 20 per second, irregular, as
/// firmware 2.1.x sends them. These check the logic, not the thresholds: those wait for real recordings.
struct RotationGestureDetectorTests {
    typealias Detector = RotationGestureDetector

    /// Readings around a turn of `angle` degrees (positive counterclockwise seen from above) over
    /// `duration`, with still periods before and after. A smooth speed profile, like a hand's.
    static func turn(angle: Double, duration: Double, axis: XRCMotionVector = XRCMotionVector(x: 0, y: 0, z: 1),
                     up: XRCMotionVector = XRCMotionVector(x: 0, y: 0, z: 1), offset: Double = 0,
                     start: Double = 1, after: Double = 1, period: Double = 0.05) -> [MotionRecording.Sample] {
        var samples: [MotionRecording.Sample] = []
        var time = 0.0
        var index = 0
        let end = start + duration + after
        while time <= end {
            // Irregular spacing, deterministic: 35 to 65 ms.
            let jitter = Double((index * 37) % 7 - 3) * 0.005
            let t = time - start
            let speed = (0...duration).contains(t) ? angle * .pi / (2 * duration) * sin(.pi * t / duration) : 0
            let rate = speed + offset
            samples.append(.init(sensor: .accelerometer, time: time, x: up.x, y: up.y, z: up.z))
            samples.append(.init(sensor: .gyroscope, time: time + 0.002, x: axis.x * rate, y: axis.y * rate,
                                 z: axis.z * rate))
            time += period + jitter
            index += 1
        }
        return samples
    }

    static func events(_ outputs: [Detector.Output]) -> [Detector.Event] {
        outputs.compactMap { if case .recognized(let event) = $0 { event } else { nil } }
    }

    @Test(arguments: [(-90.0, 0.4), (90.0, 0.4), (-180.0, 0.6), (180.0, 0.7)])
    func aTurnMakesOneEventWithItsDirectionAndSize(angle: Double, duration: Double) throws {
        let outputs = Detector.replay(Self.turn(angle: angle, duration: duration), settings: .init())
        let events = Self.events(outputs)
        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(event.direction == (angle < 0 ? .clockwise : .counterclockwise))
        #expect(abs(event.angle - abs(angle)) < abs(angle) * 0.15)
        #expect(event.size == (abs(angle) == 90 ? .quarter : .half))
        // The start and the end bracket the turn, which runs from 1 s for `duration`.
        #expect(event.start >= 0.9 && event.start <= 1.1)
        #expect(event.end >= 1 + duration * 0.7 && event.end <= 1 + duration + 0.15)
        #expect(outputs.first == .began(event.direction, at: event.start))
    }

    @Test func screenDownTheSameSpinIsTheOtherDirection() throws {
        // Seen from above, the screen against the table: the remote's z points down.
        let down = XRCMotionVector(x: 0, y: 0, z: -1)
        let events = Self.events(Detector.replay(Self.turn(angle: 90, duration: 0.4, up: down), settings: .init()))
        #expect(events.map(\.direction) == [.clockwise])
    }

    @Test func aSmallTurnOrATiltMakesNoEvent() {
        #expect(Self.events(Detector.replay(Self.turn(angle: 25, duration: 0.3), settings: .init())).isEmpty)
        // A 90° roll around the remote's top axis: no rotation around the vertical.
        let roll = Self.turn(angle: 90, duration: 0.4, axis: XRCMotionVector(x: 0, y: 1, z: 0))
        #expect(Self.events(Detector.replay(roll, settings: .init())).isEmpty)
    }

    @Test func aTurnAroundATiltedAxisIsRejectedAsNotFlat() {
        // Mostly a roll, a little vertical: starts like a turn, rejected by flatness.
        let axis = XRCMotionVector(x: 0, y: 0.92, z: 0.39)
        let outputs = Detector.replay(Self.turn(angle: 400, duration: 0.5, axis: axis), settings: .init())
        #expect(Self.events(outputs).isEmpty)
        #expect(outputs.contains { if case .rejected(let r) = $0 { r.reason == .notFlat } else { false } })
    }

    @Test func theHandsReturnDoesntMakeASecondEvent() {
        let there = Self.turn(angle: -90, duration: 0.35, after: 0)
        let back = Self.turn(angle: 90, duration: 0.35, start: 0.05, after: 1).map {
            var sample = $0
            sample.time += (there.last?.time ?? 0) + 0.05
            return sample
        }
        let events = Self.events(Detector.replay(there + back, settings: .init()))
        #expect(events.map(\.direction) == [.clockwise])
    }

    @Test func aGapInTheReadingsInterruptsTheTurn() {
        let samples = Self.turn(angle: 180, duration: 0.6).filter { !($0.time > 1.15 && $0.time < 1.6) }
        let outputs = Detector.replay(samples, settings: .init())
        #expect(Self.events(outputs).isEmpty)
        #expect(outputs.contains { if case .rejected(let r) = $0 { r.reason == .interrupted } else { false } })
    }

    @Test func stillWithAGyroscopeOffsetMakesNothingAndTheOffsetIsLearned() {
        var detector = Detector()
        for (index, sample) in Self.turn(angle: 0, duration: 0.5, offset: 3, after: 4).enumerated() {
            switch sample.sensor {
            case .accelerometer: detector.acceleration(sample.value, at: sample.time)
            case .gyroscope: #expect(detector.rotationRate(sample.value, at: sample.time).isEmpty, "reading \(index)")
            }
        }
        #expect(abs(detector.bias - 3) < 0.5)
    }

    @Test func aRecordingIsAnalysedAndExported() {
        let recording = MotionRecording(label: .clockwise, note: "quarter, \"fast\"", date: Date(timeIntervalSince1970: 0),
                                        samples: Self.turn(angle: -90, duration: 0.4))
        #expect(recording.count(.gyroscope) == recording.count(.accelerometer))
        #expect((recording.rate(.gyroscope) ?? 0) > 15)
        let csv = MotionRecording.csv([recording])
        let lines = csv.split(separator: "\n")
        #expect(lines.first == "recording,label,note,date,sensor,time_s,x,y,z")
        #expect(lines.count == recording.samples.count + 1)
        #expect(lines[1].contains("clockwise,\"quarter, \"\"fast\"\"\""))

        let still = MotionRecording(label: .still, date: .now, samples: Self.turn(angle: 0, duration: 0.4))
        let wrong = MotionRecording(label: .counterclockwise, date: .now, samples: Self.turn(angle: -90, duration: 0.4))
        let summary = CampaignSummary(recordings: [recording, still, wrong], settings: .init())
        let rows = Dictionary(uniqueKeysWithValues: summary.rows.map { ($0.label, $0) })
        #expect(rows[.clockwise]?.correct == 1)
        #expect(rows[.still]?.correct == 1)
        #expect(rows[.counterclockwise]?.missed == 1)
        #expect(rows[.counterclockwise]?.falseEvents == 1)
    }

    @Test func recordingsAreKeptBetweenLaunches() throws {
        let url = URL.temporaryDirectory.appending(path: "MotionRecordings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = MotionRecordingStore(url: url)
        let recording = MotionRecording(label: .lateral, date: Date(timeIntervalSince1970: 10),
                                        samples: Self.turn(angle: 0, duration: 0.2))
        try store.save([recording])
        #expect(store.load() == [recording])
    }
}
