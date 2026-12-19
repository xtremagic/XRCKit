#if os(iOS)
import Foundation
import Observation
import simd
import Testing
@testable import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// What the Motion tab measures doesn't depend on how often it draws: every reading reaches the charts' history
/// and the figure's estimator, the figure's attitude is exactly what a fresh estimator computes from the same
/// readings, and coming back to the tab again and again leaves nothing running behind.
/// On XRCKit's real engine with a virtual remote and a manual clock; the readings are scripted one by one.
@MainActor
@Suite(.timeLimit(.minutes(2)))
struct MotionPrecisionTests {
    @MainActor struct Bench {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let remote: XRCRemote
        let log: EventLog
        let monitor: MotionMonitor

        /// The streams XRCKit holds for every consumer.
        var streams: Int { remote.motion.streamCount }
    }

    /// The readings another consumer of the same remote receives: what XRCKit delivered, in order.
    @MainActor final class Recorder {
        var accelerations: [XRCMotionSample] = []
        var rotationRates: [XRCMotionSample] = []
        private var tasks: [Task<Void, Never>] = []

        init(_ remote: XRCRemote) {
            let accelerations = remote.motion.accelerations()
            let rotationRates = remote.motion.rotationRates()
            tasks = [
                Task { [weak self] in for await sample in accelerations { self?.accelerations.append(sample) } },
                Task { [weak self] in for await sample in rotationRates { self?.rotationRates.append(sample) } },
            ]
        }

        func stop() { for task in tasks { task.cancel() } }
    }

    final class Flag: @unchecked Sendable {
        var raised = false
    }

    private func bench() async throws -> Bench {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let log = EventLog(capacity: 1000)
        let monitor = MotionMonitor(remote: remote, log: log)
        await simulator.settle()
        return Bench(simulator: simulator, virtual: virtual, remote: remote, log: log, monitor: monitor)
    }

    // MARK: Script

    /// 1.5 s flat (the gyroscope's offset is measured), then turns around the vertical at 60 sin(2πt/2.5) °/s
    /// with a roll of 20° sin(2πt/5), with seeded sensor noise and a constant gyroscope offset, as on a real remote.
    private static let motion: XRCMotionScenario = {
        let wave = XRCMotionScenario(duration: nil) { time in
            let t = Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
            let roll = 20 * sin(2 * .pi * t / 5) * .pi / 180
            let rollRate = 20 * (2 * .pi / 5) * cos(2 * .pi * t / 5)
            let yawRate = 60 * sin(2 * .pi * t / 2.5)
            return .init(acceleration: XRCMotionVector(x: -sin(roll), y: 0, z: cos(roll)),
                         rotationRate: XRCMotionVector(x: -sin(roll) * yawRate, y: rollRate, z: cos(roll) * yawRate))
        }
        return XRCMotionScenario.flat(for: .milliseconds(1500)).then(wave).noise(acceleration: 0.004, rotationRate: 0.3, seed: 7)
    }()

    private static let offset = XRCMotionVector(x: 1.2, y: -0.8, z: 2.5)

    private static func reading(_ index: Int) -> (acceleration: XRCMotionVector, rotationRate: XRCMotionVector) {
        let reading = motion.reading(at: .milliseconds(50 * index))
        let rate = reading.rotationRate
        return (reading.acceleration,
                XRCMotionVector(x: rate.x + offset.x, y: rate.y + offset.y, z: rate.z + offset.z))
    }

    /// The monitor's publication rule (``MotionMonitor/attitudeResolution``), applied to a reference estimator.
    private static func published(_ estimator: RemoteAttitudeEstimator, current: RemoteAttitude?,
                                  force: Bool = false) -> RemoteAttitude? {
        guard var next = estimator.attitude else { return nil }
        guard let current else { return next }
        if simd_dot(next.quaternion, current.quaternion) < 0 { next.quaternion = -next.quaternion }
        let resolution = MotionMonitor.attitudeResolution
        let changed = force || next.angle(to: current) >= resolution
            || abs(next.turned - current.turned) >= resolution
            || next.followsTurns != current.followsTurns || next.isCalibrated != current.isCalibrated
            || next.isStill != current.isStill
        return changed ? next : current
    }

    // MARK: Every reading, bit for bit

    /// 100 accelerometer and 100 gyroscope readings (5 s, under the charts' 6 s window and 200 per sensor), each
    /// delivered on its own: the gyroscope's 20 ms after the accelerometer's.
    @Test func everyReadingReachesTheHistoryAndTheEstimatorUnchanged() async throws {
        let b = try await bench()
        let recorder = Recorder(b.remote)
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.monitor.isAccelerometerRunning && b.monitor.isGyroscopeRunning)

        // The reference: a fresh estimator, as the monitor's at the start (accelerometer, then gyroscope).
        var reference = RemoteAttitudeEstimator()
        reference.gyroscopeStopped()
        var expected = Self.published(reference, current: nil, force: true)
        var publications = 0
        var mismatches: [String] = []

        func check(_ step: String) {
            let shown = b.monitor.attitude
            if shown != expected { mismatches.append("\(step): attitude \(String(describing: shown)) ≠ \(String(describing: expected))") }
            let offset = reference.isCalibrated ? reference.offset : nil
            if b.monitor.gyroscopeOffset != offset {
                mismatches.append("\(step): offset \(String(describing: b.monitor.gyroscopeOffset)) ≠ \(String(describing: offset))")
            }
        }

        let count = 100
        for index in 0..<count {
            let reading = Self.reading(index)
            b.virtual.setAcceleration(reading.acceleration)
            await b.simulator.settle()
            let acceleration = try #require(recorder.accelerations.last)
            #expect(recorder.accelerations.count == index + 1)
            reference.acceleration(acceleration)
            let afterAcceleration = Self.published(reference, current: expected)
            if afterAcceleration != expected { publications += 1 }
            expected = afterAcceleration
            check("acceleration \(index)")

            await b.simulator.advance(by: .milliseconds(20))
            b.virtual.setRotationRate(reading.rotationRate)
            await b.simulator.settle()
            let rotationRate = try #require(recorder.rotationRates.last)
            #expect(recorder.rotationRates.count == index + 1)
            reference.rotationRate(rotationRate)
            let afterRotation = Self.published(reference, current: expected)
            if afterRotation != expected { publications += 1 }
            expected = afterRotation
            check("rotation \(index)")
            await b.simulator.advance(by: .milliseconds(30))
        }

        // The attitude: identical at every step (quaternion, turned, flags), and the gyroscope's offset too.
        #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")
        let final = try #require(b.monitor.attitude)
        #expect(final.isCalibrated && final.followsTurns, "the scenario calibrates, then turns")
        #expect(abs(final.turned) > 1, "the figure turned: \(final.turned)")
        #expect(publications > 50, "the turns are published: \(publications)")
        let offset = try #require(b.monitor.gyroscopeOffset)
        #expect(abs(offset.x - Self.offset.x) < 0.3 && abs(offset.z - Self.offset.z) < 0.3, "offset \(offset)")

        // The charts' history: every reading, in order, with its value and reception time.
        #expect(recorder.accelerations.count == count && recorder.rotationRates.count == count)
        #expect(b.monitor.accelerations.count == count)
        #expect(b.monitor.rotationRates.count == count)
        #expect(b.monitor.accelerations.map(\.value) == recorder.accelerations.map(\.value))
        #expect(b.monitor.rotationRates.map(\.value) == recorder.rotationRates.map(\.value))
        let ids = (b.monitor.accelerations + b.monitor.rotationRates).map(\.id).sorted()
        #expect(ids == Array(0..<(2 * count)), "one point per reading, none dropped or doubled")
        for (points, samples) in [(b.monitor.accelerations, recorder.accelerations),
                                  (b.monitor.rotationRates, recorder.rotationRates)] {
            for index in 1..<count {
                let gap = points[index].time - points[index - 1].time
                let received = samples[index].receivedAt - samples[index - 1].receivedAt
                let seconds = Double(received.components.seconds) + Double(received.components.attoseconds) / 1e18
                #expect(abs(gap - seconds) < 1e-9, "point \(index): \(gap) s ≠ \(seconds) s")
            }
        }
        recorder.stop()
    }

    /// The same 100 pairs, each sent at once, as the virtual remote's scenarios do: both readings have the same
    /// reception time. The monitor reads each sensor in its own task, so which of the pair it processes first
    /// is up to the main actor's scheduling (usually the accelerometer's, the order XRCKit delivers them; not
    /// always). Whatever the order, every reading is processed once, and the attitude is bit for bit a fresh
    /// estimator's fed in the order the monitor used (read from the charts' point ids, numbered as processed).
    /// The order does change the estimator's result, by less than the figure's 0.2° resolution.
    @Test func simultaneousReadingsGiveTheReferenceAttitudeInTheOrderProcessed() async throws {
        let b = try await bench()
        let recorder = Recorder(b.remote)
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.monitor.isAccelerometerRunning && b.monitor.isGyroscopeRunning)

        var reference = RemoteAttitudeEstimator()
        reference.gyroscopeStopped()
        var expected = Self.published(reference, current: nil, force: true)
        var mismatches: [String] = []
        var orderMatters = false
        var largestOrderEffect = 0.0
        var gyroscopeFirst: [Int] = []

        let count = 100
        for index in 0..<count {
            let reading = Self.reading(index)
            b.virtual.setAcceleration(reading.acceleration)
            b.virtual.setRotationRate(reading.rotationRate)
            await b.simulator.settle()
            #expect(recorder.accelerations.count == index + 1 && recorder.rotationRates.count == index + 1)
            let acceleration = try #require(recorder.accelerations.last)
            let rotationRate = try #require(recorder.rotationRates.last)
            #expect(acceleration.receivedAt == rotationRate.receivedAt, "pair \(index): same instant")

            // The order the monitor processed the pair in: its chart points are numbered as processed.
            let accelerationID = try #require(b.monitor.accelerations.last?.id)
            let rotationID = try #require(b.monitor.rotationRates.last?.id)
            #expect(Set([accelerationID, rotationID]) == [2 * index, 2 * index + 1], "pair \(index): each reading once")
            let accelerationFirst = accelerationID < rotationID
            if !accelerationFirst { gyroscopeFirst.append(index) }

            // The monitor publishes after each reading: the reference too, in the same order.
            var other = reference
            if accelerationFirst {
                reference.acceleration(acceleration)
                expected = Self.published(reference, current: expected)
                reference.rotationRate(rotationRate)
                expected = Self.published(reference, current: expected)
            } else {
                reference.rotationRate(rotationRate)
                expected = Self.published(reference, current: expected)
                reference.acceleration(acceleration)
                expected = Self.published(reference, current: expected)
            }
            if b.monitor.attitude != expected {
                mismatches.append("pair \(index): \(String(describing: b.monitor.attitude)) ≠ \(String(describing: expected))")
            }
            let offset = reference.isCalibrated ? reference.offset : nil
            if b.monitor.gyroscopeOffset != offset { mismatches.append("pair \(index): offset differs") }

            // The same pair the other way round, from the same state.
            if accelerationFirst {
                other.rotationRate(rotationRate)
                other.acceleration(acceleration)
            } else {
                other.acceleration(acceleration)
                other.rotationRate(rotationRate)
            }
            if let swapped = other.attitude, let attitude = reference.attitude, swapped != attitude {
                orderMatters = true
                largestOrderEffect = max(largestOrderEffect, swapped.angle(to: attitude),
                                         abs(swapped.turned - attitude.turned))
            }

            await b.simulator.advance(by: .milliseconds(50))
        }

        #expect(mismatches.isEmpty, "\(mismatches.prefix(5))")
        #expect(orderMatters, "the comparison can tell one order from the other")
        // Measured: up to about 0.1° in one step (the tilt's gravity correction applied before or after the
        // rotation), below the figure's resolution; never with a real remote, whose readings never share an instant.
        #expect(largestOrderEffect < MotionMonitor.attitudeResolution,
                "the order's effect: \(largestOrderEffect)°; gyroscope first at pairs \(gyroscopeFirst)")
        let final = try #require(b.monitor.attitude)
        #expect(final.isCalibrated && final.followsTurns && abs(final.turned) > 1)
        #expect(b.monitor.accelerations.map(\.value) == recorder.accelerations.map(\.value))
        #expect(b.monitor.rotationRates.map(\.value) == recorder.rotationRates.map(\.value))
        for index in 0..<count {
            #expect(b.monitor.accelerations[index].time == b.monitor.rotationRates[index].time, "pair \(index)")
        }
        recorder.stop()
    }

    // MARK: Coming back to the tab

    /// What the shown tab reads: a change of any of it after the tab is hidden would be a late refresh.
    private func observeShownState(of monitor: MotionMonitor, _ flag: Flag) {
        withObservationTracking {
            _ = monitor.attitude
            _ = monitor.accelerations
            _ = monitor.rotationRates
            _ = monitor.turns
            _ = monitor.acceleration
            _ = monitor.rotationRate
            _ = monitor.orientation
            _ = monitor.accelerometerRate
            _ = monitor.gyroscopeRate
        } onChange: {
            flag.raised = true
        }
    }

    @Test func comingBackAHundredTimesLeavesNothingBehind() async throws {
        let b = try await bench()
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        b.monitor.isTurnsOn = true
        b.virtual.startMotion(Self.motion)

        // The first visit: what one second of readings gives.
        b.monitor.isActive = true
        await b.simulator.settle()
        let streams = b.streams
        #expect(streams == 4, "accelerometer, orientation changes, gyroscope, turns")
        await b.simulator.advance(by: .seconds(1))
        let perSecond = (b.monitor.accelerations.count, b.monitor.rotationRates.count)
        #expect(perSecond.0 >= 19 && perSecond.1 >= 19)

        // 100 returns; each visit lasts 120 ms, so a trailing refresh may be waiting when the tab goes away.
        for visit in 0..<100 {
            b.monitor.isActive = false
            await b.simulator.settle()
            #expect(b.streams == 0, "visit \(visit): hidden, no stream")
            #expect(!b.monitor.isAccelerometerRunning && !b.monitor.isGyroscopeRunning && !b.monitor.isTurnsRunning)
            await b.simulator.advance(by: .milliseconds(70))
            b.monitor.isActive = true
            await b.simulator.settle()
            #expect(b.streams == streams, "visit \(visit): as many streams as the first time")
            await b.simulator.advance(by: .milliseconds(120))
        }
        #expect(b.log.entries.filter { $0.title == "Motion paused" }.count == 100)
        #expect(b.log.entries.filter { $0.title == "Motion resumed" }.count == 101)

        // Shown once more: one point per reading, as at the first visit (no duplicated consumer).
        b.monitor.isActive = false
        await b.simulator.settle()
        b.monitor.isActive = true
        await b.simulator.settle()
        #expect(b.streams == streams)
        #expect(b.monitor.accelerations.isEmpty && b.monitor.rotationRates.isEmpty, "the charts start empty")
        let recorder = Recorder(b.remote)
        await b.simulator.settle()
        await b.simulator.advance(by: .seconds(1))
        #expect(abs(recorder.accelerations.count - perSecond.0) <= 1)
        #expect(b.monitor.accelerations.count == recorder.accelerations.count)
        #expect(b.monitor.rotationRates.count == recorder.rotationRates.count)
        #expect(b.monitor.accelerations.map(\.value) == recorder.accelerations.map(\.value))
        let ids = (b.monitor.accelerations + b.monitor.rotationRates).map(\.id)
        #expect(Set(ids).count == ids.count)
        recorder.stop()

        // Hidden for good: nothing more changes, however long the remote keeps moving.
        b.monitor.isActive = false
        await b.simulator.settle()
        #expect(b.streams == 0)
        let flag = Flag()
        observeShownState(of: b.monitor, flag)
        let entries = b.log.entries.count
        await b.simulator.advance(by: .seconds(2))
        #expect(!flag.raised, "no refresh after the tab is hidden")
        #expect(b.log.entries.count == entries)
        #expect(b.monitor.attitude == nil && b.monitor.accelerations.isEmpty && b.monitor.rotationRates.isEmpty)
        b.virtual.stopMotion()
    }
}
#endif
