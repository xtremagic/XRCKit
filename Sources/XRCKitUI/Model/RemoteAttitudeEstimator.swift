#if os(iOS)
import Foundation
import simd
import XRCKit

/// Follows the remote's attitude from its accelerometer and gyroscope readings: a quaternion complementary
/// filter (Mahony style, proportional term only).
///
/// - The gyroscope turns the attitude, integrated with the readings' reception times (trapezoid rule).
/// - Gravity, from the accelerometer, pulls the tilt back, more while the remote is still, not at all while
///   the readings are far from 1 g (the hand's own acceleration).
/// - At rest, the gyroscope's offset is measured and removed, and turns aren't integrated. Until the offset
///   is first measured (about a second at rest), the gyroscope isn't integrated at all: a real remote's
///   offset reaches several degrees per second, which would spin the figure.
/// - The remote has no compass: the turn around the vertical is relative. The reference is set at the first
///   reading, after a long interruption and by ``resetHeading()``: the remote is shown with its top pointing
///   away from the viewer when it lies flat, its face toward the viewer when it stands. See ``heading(of:)``.
///
/// Pure and driven by the readings' times: the same readings always give the same attitude. Without gyroscope
/// readings it follows the tilt alone, the shortest way, like XRCKit's orientation.
///
/// When only the accelerometer stops (``accelerometerStopped()``), the attitude is forgotten but the measured
/// offset is kept while the gyroscope's readings go on without a gap: see ``isOffsetKept``.
struct RemoteAttitudeEstimator {
    struct Parameters {
        /// Gravity's pull on the tilt, per second, while moving and while still.
        var movingGain = 1.0
        var stillGain = 3.0
        /// Readings within this of 1 g are fully trusted for gravity; trust falls to zero at `untrustedAcceleration`.
        var trustedAcceleration = 0.05
        var untrustedAcceleration = 0.3
        /// Without the gyroscope, the share of the tilt error corrected at each accelerometer reading.
        var tiltSmoothing = 0.5
        /// A gyroscope step longer than this isn't integrated: the rotation during it is unknown (seconds).
        var maximumStep = 0.3
        /// Without any reading for this long, the attitude starts again from gravity (a reconnection, seconds).
        var restartGap = 2.0
        /// Gyroscope readings older than this: the tilt follows gravity alone (seconds).
        var gyroscopeTimeout = 0.5
        /// An accelerometer reading older than this doesn't correct the tilt (seconds).
        var accelerationFreshness = 0.3

        // Stillness and the gyroscope's offset. The offset itself isn't bounded: a remote at rest can read
        // several °/s; only the spread of the readings tells rest.
        /// Seconds of readings examined, and the shortest span and fewest gyroscope readings that may show rest.
        var stillWindow = 1.0
        var stillMinimumSpan = 0.8
        var stillMinimumCount = 8
        /// Each accelerometer reading within this of 1 g, in g, to enter rest; beyond `stillExitAcceleration`
        /// rest ends (hysteresis).
        var stillAcceleration = 0.06
        var stillExitAcceleration = 0.1
        /// Each gyroscope axis' standard deviation over the window, and each reading's distance from the
        /// window's mean, in °/s.
        var stillDeviation = 0.5
        var stillSpread = 2.0
        /// Once measured, the window's mean must be within this of the current offset (°/s); rest ends when a
        /// reading is farther than `stillExitRate` from it. A slower turn is taken for rest.
        var stillRate = 3.0
        var stillExitRate = 3.0
        /// A window still this long (seconds) measures the offset again even far from the current one.
        var relearnWindow = 3.0
        /// Share of the difference applied when rest starts again, then time constant of the offset's
        /// refinement while at rest (seconds).
        var offsetBlend = 0.25
        var offsetTimeConstant = 20.0

        static let standard = Parameters()
    }

    let parameters: Parameters

    /// The rotation from the remote's axes to the room's; nil until the first accelerometer reading.
    private(set) var rotation: simd_quatd?
    /// The gyroscope's offset at rest, °/s, in the remote's axes.
    private(set) var offset = SIMD3<Double>.zero
    /// Whether the offset was measured since the readings (re)started.
    private(set) var isCalibrated = false
    private(set) var isStill = false
    /// Degrees turned around the vertical since the reference, positive counterclockwise seen from above.
    private(set) var turned: Double = 0
    /// Gyroscope steps not integrated because they were too long.
    private(set) var interruptions = 0
    /// Times the attitude started again after a long interruption.
    private(set) var restarts = 0
    /// The offset was measured before the accelerometer stopped (``accelerometerStopped()``) and is kept, not yet
    /// confirmed: the gyroscope's readings must go on without a step longer than
    /// ``Parameters/maximumStep`` until the tilt is known again and a gyroscope step is integrated. Any such gap
    /// (a disconnection, another remote), a long interruption or the gyroscope's stop forgets it: the offset is
    /// then measured again at the next rest.
    private(set) var isOffsetKept = false

    private var origin: ContinuousClock.Instant?
    private var latestTime: Double?
    private var gyroscope: (time: Double, rate: SIMD3<Double>)?
    private var acceleration: (time: Double, value: SIMD3<Double>)?
    private var window: [(time: Double, rate: SIMD3<Double>, quiet: Bool)] = []
    private var needsTiltSnap = false

    init(parameters: Parameters = .standard) {
        self.parameters = parameters
    }

    /// The attitude to show, nil until gravity is known.
    var attitude: RemoteAttitude? {
        guard let rotation else { return nil }
        return RemoteAttitude(quaternion: rotation.vector, turned: turned, followsTurns: followsGyroscope(at: latestTime),
                              isCalibrated: isCalibrated, isStill: isStill)
    }

    // MARK: Readings

    /// Takes an accelerometer reading, in g.
    mutating func acceleration(_ sample: XRCMotionSample) {
        let time = seconds(sample.receivedAt)
        restartIfInterrupted(at: time)
        let value = SIMD3(sample.value)
        let length = simd_length(value)
        guard length.isFinite, length > 0.3 else { return }
        acceleration = (time, value)
        let up = value / length
        guard let rotation else {
            initialize(up: up)
            return
        }
        let trust = trust(length)
        if !followsGyroscope(at: time) || !isCalibrated {
            self.rotation = tilted(rotation, toward: up, fraction: parameters.tiltSmoothing * trust)
        } else if needsTiltSnap, trust >= 0.8 {
            // After a gap the tilt may be off: gravity sets it at once.
            self.rotation = tilted(rotation, toward: up, fraction: 1)
            needsTiltSnap = false
        }
    }

    /// Takes a gyroscope reading, in °/s.
    mutating func rotationRate(_ sample: XRCMotionSample) {
        let time = seconds(sample.receivedAt)
        restartIfInterrupted(at: time)
        let rate = SIMD3(sample.value)
        guard rate.x.isFinite, rate.y.isFinite, rate.z.isFinite else { return }
        guard let previous = gyroscope else {
            gyroscope = (time, rate)
            return
        }
        let step = time - previous.time
        // A reading older than the previous one is ignored; one at the same instant replaces it.
        guard step >= 0 else { return }
        gyroscope = (time, rate)
        if isOffsetKept {
            if step > parameters.maximumStep {
                // The readings stopped meanwhile: nothing proves it is still this remote's offset.
                forgetKeptOffset()
            } else if self.rotation != nil {
                isOffsetKept = false   // continuous from the measure until the tilt is known again
            }
        }
        guard step > 0, self.rotation != nil else { return }
        guard step <= parameters.maximumStep else {
            interruptions += 1
            needsTiltSnap = true
            window.removeAll()
            isStill = false
            return
        }
        // May undo the drift of a still window: read the rotation after it.
        updateStillness(rate, at: time, step: step)
        // Until the offset is measured, the tilt follows gravity alone (see the accelerometer).
        guard let rotation, isCalibrated else { return }

        // The rate over the step, offset removed; nothing while at rest.
        let measured = isStill ? .zero : (previous.rate + rate) / 2 - offset
        var omega = measured * (.pi / 180)
        if let acceleration, abs(time - acceleration.time) <= parameters.accelerationFreshness {
            let length = simd_length(acceleration.value)
            let measuredUp = acceleration.value / length
            let estimatedUp = rotation.inverse.act(SIMD3(0, 0, 1))
            let gain = isStill ? parameters.stillGain : parameters.movingGain
            omega += simd_cross(measuredUp, estimatedUp) * (gain * trust(length))
        }
        // The turn around the vertical counts the gyroscope only, never the correction.
        turned += rotation.act(measured).z * step
        let angle = simd_length(omega) * step
        var next = rotation
        if angle > 1e-12 {
            next = rotation * simd_quatd(angle: angle, axis: omega / simd_length(omega))
        }
        self.rotation = next.normalized
    }

    /// The gyroscope stopped: the tilt follows gravity alone until it is back. The offset is kept, unless it was
    /// only kept across a stop of the accelerometer (``isOffsetKept``): nothing then follows the remote at all.
    mutating func gyroscopeStopped() {
        gyroscope = nil
        window.removeAll()
        isStill = false
        if isOffsetKept { forgetKeptOffset() }
    }

    /// The accelerometer stopped while the gyroscope's readings go on. The attitude is forgotten: nothing measures
    /// the tilt meanwhile; it starts again from gravity at the next accelerometer reading, with the heading as the
    /// reference and Turned at 0, like at the first reading. A measured offset is kept (``isOffsetKept``), so that
    /// a restart of the accelerometer alone doesn't need a new calibration. The gyroscope's latest reading stays
    /// the reference of its next step: no step spans the stop.
    mutating func accelerometerStopped() {
        rotation = nil
        acceleration = nil
        window.removeAll()
        isStill = false
        turned = 0
        needsTiltSnap = false
        isOffsetKept = isCalibrated
    }

    /// Makes the remote's current heading the reference: see ``heading(of:)``. Keeps the tilt and the offset.
    mutating func resetHeading() {
        guard let rotation else { return }
        self.rotation = Self.removingHeading(from: rotation)
        turned = 0
    }

    // MARK: Reference

    /// The remote's heading in the room, degrees counterclockwise seen from above, 0 for the reference: the
    /// remote's top pointing away from the viewer, or, the more it stands, its face toward the viewer. When
    /// neither is defined (its top or back pointing straight up), its right side pointing right.
    static func heading(of rotation: simd_quatd) -> Double {
        let top = rotation.act(SIMD3(0, 1, 0))
        let back = rotation.act(SIMD3(0, 0, -1))
        let standing = top.z * top.z
        let forward = SIMD2(top.x + standing * back.x, top.y + standing * back.y)
        if simd_length(forward) >= 0.3 {
            return atan2(-forward.x, forward.y) * 180 / .pi
        }
        let right = rotation.act(SIMD3(1, 0, 0))
        return atan2(right.y, right.x) * 180 / .pi
    }

    static func removingHeading(from rotation: simd_quatd) -> simd_quatd {
        let heading = Self.heading(of: rotation) * .pi / 180
        return (simd_quatd(angle: -heading, axis: SIMD3(0, 0, 1)) * rotation).normalized
    }

    // MARK: Private

    private mutating func initialize(up: SIMD3<Double>) {
        rotation = Self.removingHeading(from: simd_quatd(from: up, to: SIMD3(0, 0, 1)))
        turned = 0
        needsTiltSnap = false
    }

    /// Without readings for a while (a disconnection, a long vibration), the attitude starts again from gravity.
    /// The offset is kept but measured again directly at the next rest: it may be another remote.
    private mutating func restartIfInterrupted(at time: Double) {
        defer { latestTime = max(latestTime ?? time, time) }
        guard let latestTime, time - latestTime > parameters.restartGap else { return }
        rotation = nil
        gyroscope = nil
        acceleration = nil
        window.removeAll()
        isStill = false
        isCalibrated = false
        isOffsetKept = false
        turned = 0
        restarts += 1
    }

    private mutating func forgetKeptOffset() {
        isOffsetKept = false
        isCalibrated = false
        isStill = false
        window.removeAll()
    }

    private func followsGyroscope(at time: Double?) -> Bool {
        guard let gyroscope, let time else { return false }
        return time - gyroscope.time <= parameters.gyroscopeTimeout
    }

    /// How much an accelerometer reading of this length tells where the ground is, from 0 to 1.
    private func trust(_ length: Double) -> Double {
        let error = abs(length - 1)
        let p = parameters
        return min(max((p.untrustedAcceleration - error) / (p.untrustedAcceleration - p.trustedAcceleration), 0), 1)
    }

    /// `rotation` turned so that the remote's up direction moves toward `up` by `fraction` of the shortest way.
    private func tilted(_ rotation: simd_quatd, toward up: SIMD3<Double>, fraction: Double) -> simd_quatd {
        guard fraction > 0 else { return rotation }
        let estimatedUp = rotation.inverse.act(SIMD3(0, 0, 1))
        let correction = simd_quatd(from: up, to: estimatedUp)
        let partial = simd_slerp(simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), correction, min(fraction, 1))
        return (rotation * partial).normalized
    }

    private mutating func updateStillness(_ rate: SIMD3<Double>, at time: Double, step: Double) {
        let p = parameters
        let accelerationError = acceleration.map { abs(simd_length($0.value) - 1) } ?? .infinity
        if isStill {
            if accelerationError > p.stillExitAcceleration || simd_length(rate - offset) > p.stillExitRate {
                isStill = false
                window.removeAll()
            } else {
                offset += (rate - offset) * min(1, step / p.offsetTimeConstant)
                return
            }
        }
        window.append((time, rate, accelerationError <= p.stillAcceleration))
        window.removeAll { $0.time < time - p.relearnWindow }
        let recent = window.filter { $0.time >= time - p.stillWindow }
        guard let first = recent.first, recent.count >= p.stillMinimumCount,
              time - first.time >= p.stillMinimumSpan, recent.allSatisfy(\.quiet),
              let mean = Self.stillMean(recent.map(\.rate), parameters: p) else { return }
        if !isCalibrated {
            offset = mean   // nothing was integrated before
        } else if simd_length(mean - offset) <= p.stillRate {
            offset += (mean - offset) * p.offsetBlend
        } else {
            // Far from the current offset: only a long rest measures it again.
            guard let oldest = window.first, time - oldest.time >= p.relearnWindow * 0.9,
                  window.allSatisfy(\.quiet),
                  let longMean = Self.stillMean(window.map(\.rate), parameters: p) else { return }
            undoRotation(measuredAt: longMean, over: time - oldest.time)
            offset = longMean
        }
        isCalibrated = true
        isStill = true
        window.removeAll()
    }

    /// The remote was still during the window just measured: what the old offset let the gyroscope turn
    /// meanwhile is undone, so that a wrong offset's drift doesn't stay in the heading.
    private mutating func undoRotation(measuredAt mean: SIMD3<Double>, over duration: Double) {
        guard let rotation, duration > 0 else { return }
        let drift = (mean - offset) * duration   // degrees, in the remote's axes
        turned -= rotation.act(drift).z
        let angle = simd_length(drift) * .pi / 180
        guard angle > 1e-12 else { return }
        self.rotation = (rotation * simd_quatd(angle: -angle, axis: simd_normalize(drift))).normalized
    }

    /// The mean of readings that look still, or nil.
    private static func stillMean(_ rates: [SIMD3<Double>], parameters p: Parameters) -> SIMD3<Double>? {
        guard !rates.isEmpty else { return nil }
        let mean = rates.reduce(.zero, +) / Double(rates.count)
        guard rates.allSatisfy({ simd_length($0 - mean) <= p.stillSpread }) else { return nil }
        let variance = rates.reduce(SIMD3<Double>.zero) { $0 + ($1 - mean) * ($1 - mean) } / Double(rates.count)
        guard variance.max() <= p.stillDeviation * p.stillDeviation else { return nil }
        return mean
    }

    private mutating func seconds(_ instant: ContinuousClock.Instant) -> Double {
        let origin = self.origin ?? instant
        self.origin = origin
        let parts = origin.duration(to: instant).components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
#endif
