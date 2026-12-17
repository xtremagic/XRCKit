import Foundation
import Testing
import XRCKit
@testable import XRCDemo

/// Rotation Lab's instrumented detector and XRCKit's `XRCTurnDetector` are the same algorithm: with the same
/// thresholds, the same readings give the same turns. The calibration replays Rotation Lab's detector, so this
/// is what makes its results hold for XRCKit's presets.
struct TurnDetectorParityTests {
    static func labSettings(_ s: XRCTurnSettings) -> RotationGestureDetector.Settings {
        func seconds(_ d: Duration) -> Double { Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18 }
        return RotationGestureDetector.Settings(
            startRate: s.startRate, endRate: s.endRate, endHold: seconds(s.endHold), minimumAngle: s.minimumAngle,
            minimumPeakRate: s.minimumPeakRate, minimumDuration: seconds(s.minimumDuration),
            maximumDuration: seconds(s.maximumDuration), minimumFlatness: s.minimumFlatness,
            refractory: seconds(s.refractory), maximumGap: seconds(s.maximumGap))
    }

    @Test(arguments: [(-90.0, 0.6), (95.0, 1.4), (-185.0, 1.8), (30.0, 0.8), (-28.0, 1.2), (60.0, 2.6)])
    func sameTurns(angle: Double, duration: Double) {
        let samples = RotationGestureDetectorTests.turn(angle: angle, duration: duration, offset: -2.6)
            + RotationGestureDetectorTests.turn(angle: -angle * 0.5, duration: duration, offset: -2.6)
                .map { MotionRecording.Sample(sensor: $0.sensor, time: $0.time + 10, x: $0.x, y: $0.y, z: $0.z) }
        let origin = ContinuousClock.now
        for preset in [XRCTurnSettings.sensitive, .standard, .strict] {
            let lab = RotationGestureDetector.replay(samples, settings: Self.labSettings(preset))
                .compactMap { if case .recognized(let event) = $0 { event } else { nil } }
            var kit = XRCTurnDetector(settings: preset)
            var turns: [XRCTurn] = []
            for sample in samples.sorted(by: { $0.time < $1.time }) {
                let reading = XRCMotionSample(value: sample.value,
                                              receivedAt: origin.advanced(by: .microseconds(Int64((sample.time * 1e6).rounded()))))
                switch sample.sensor {
                case .accelerometer: kit.acceleration(reading)
                case .gyroscope: if let turn = kit.rotationRate(reading) { turns.append(turn) }
                }
            }
            #expect(turns.count == lab.count)
            for (turn, event) in zip(turns, lab) {
                #expect((turn.direction == .clockwise) == (event.direction == .clockwise))
                #expect(abs(turn.angle - event.angle) < 0.01)
                #expect(abs(turn.peakRate - event.peakRate) < 0.01)
            }
        }
    }
}
