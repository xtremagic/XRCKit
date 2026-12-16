import Foundation
import Observation
import XRCKit

/// The Motion tab's state: which sensors the user turned on, and a short history of readings for the
/// charts. Everything comes from XRCKit's public streams; nothing is measured while both switches are off.
@MainActor
@Observable
final class MotionMonitor {
    /// One reading, its time in seconds since the monitor was created.
    struct Point: Identifiable, Hashable {
        let id: Int
        let time: Double
        let value: XRCMotionVector
    }

    /// Seconds of history shown by the charts.
    static let window: Double = 6
    /// Readings kept per sensor: the window at 20 per second, with a margin.
    static let capacity = 200

    let remote: XRCRemote
    let log: EventLog
    /// DEBUG only, with the `-XRCDemoSimulatedMotion` launch argument: readings made up by XRCDemo, to
    /// show the tab without a remote. Never presented as a remote's readings.
    let isSimulated: Bool

    /// Asks XRCKit for accelerometer readings (and the orientation computed from them).
    var isAccelerometerOn = false {
        didSet { if isAccelerometerOn != oldValue { accelerometerChanged() } }
    }
    /// Asks XRCKit for gyroscope readings.
    var isGyroscopeOn = false {
        didSet { if isGyroscopeOn != oldValue { gyroscopeChanged() } }
    }

    private(set) var accelerations: [Point] = []
    private(set) var rotationRates: [Point] = []
    /// The orientation from the simulation; in normal use, XRCKit's.
    private(set) var simulatedOrientation: XRCOrientation?

    @ObservationIgnored private var accelerometerTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var gyroscopeTask: Task<Void, Never>?
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private let origin = ContinuousClock.now

    init(remote: XRCRemote, log: EventLog, isSimulated: Bool = false) {
        self.remote = remote
        self.log = log
        self.isSimulated = isSimulated
    }

    deinit {
        // Ending the streams lets XRCKit turn the sensors off.
        for task in accelerometerTasks { task.cancel() }
        gyroscopeTask?.cancel()
    }

    // MARK: What the views show

    var acceleration: XRCMotionVector? {
        isSimulated ? (isAccelerometerOn ? accelerations.last?.value : nil) : remote.motion.acceleration?.value
    }

    var rotationRate: XRCMotionVector? {
        isSimulated ? (isGyroscopeOn ? rotationRates.last?.value : nil) : remote.motion.rotationRate?.value
    }

    var orientation: XRCOrientation? {
        isSimulated ? (isAccelerometerOn ? simulatedOrientation : nil) : remote.motion.orientation
    }

    var accelerometerState: XRCSensorState {
        isSimulated ? (isAccelerometerOn ? .on : .off) : remote.motion.accelerometerState
    }

    var gyroscopeState: XRCSensorState {
        isSimulated ? (isGyroscopeOn ? .on : .off) : remote.motion.gyroscopeState
    }

    var accelerometerRate: Double? { isSimulated ? (isAccelerometerOn ? 20 : nil) : remote.motion.accelerometerRate }
    var gyroscopeRate: Double? { isSimulated ? (isGyroscopeOn ? 20 : nil) : remote.motion.gyroscopeRate }

    /// The start of the charts' time axis.
    var windowStart: Double { max(0, (accelerations.last?.time ?? rotationRates.last?.time ?? 0) - Self.window) }

    // MARK: Streams

    private func accelerometerChanged() {
        for task in accelerometerTasks { task.cancel() }
        accelerometerTasks = []
        accelerations = []
        simulatedOrientation = nil
        log.append(.motion, isAccelerometerOn ? "Accelerometer requested" : "Accelerometer released")
        guard isAccelerometerOn else { return }
        if isSimulated {
            accelerometerTasks = [Task { [weak self] in await self?.simulate(accelerometer: true) }]
            return
        }
        let readings = remote.motion.accelerations()
        let changes = remote.motion.orientationChanges()
        // Two streams, one Bluetooth subscription: XRCKit shares it.
        accelerometerTasks = [
            Task { [weak self] in
                for await sample in readings { self?.append(sample.value, at: sample.receivedAt, to: \.accelerations) }
            },
            Task { [weak self] in
                for await orientation in changes {
                    self?.log.append(.motion, "Orientation: \(orientation.position)",
                                     details: [orientation.isStill ? "still" : "moving",
                                               String(format: "pitch %+.0f°", orientation.pitch)])
                }
            },
        ]
    }

    private func gyroscopeChanged() {
        gyroscopeTask?.cancel()
        gyroscopeTask = nil
        rotationRates = []
        log.append(.motion, isGyroscopeOn ? "Gyroscope requested" : "Gyroscope released")
        guard isGyroscopeOn else { return }
        if isSimulated {
            gyroscopeTask = Task { [weak self] in await self?.simulate(accelerometer: false) }
            return
        }
        let readings = remote.motion.rotationRates()
        gyroscopeTask = Task { [weak self] in
            for await sample in readings { self?.append(sample.value, at: sample.receivedAt, to: \.rotationRates) }
        }
    }

    private func append(_ value: XRCMotionVector, at instant: ContinuousClock.Instant,
                        to history: ReferenceWritableKeyPath<MotionMonitor, [Point]>) {
        let elapsed = instant - origin
        let time = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        self[keyPath: history].append(Point(id: nextID, time: time, value: value))
        nextID += 1
        let excess = self[keyPath: history].count - Self.capacity
        if excess > 0 { self[keyPath: history].removeFirst(excess) }
    }

    // MARK: Simulation (DEBUG)

    /// A remote slowly rocked by hand, tilted left and right and to and fro. Readings every 50 ms.
    private func simulate(accelerometer: Bool) async {
        var step = 0
        while !Task.isCancelled {
            let now = ContinuousClock.now
            let t = Double(step) * 0.05
            let roll = 70 * sin(t * 0.6) * .pi / 180
            let pitch = 25 * sin(t * 0.37) * .pi / 180
            let up = XRCMotionVector(x: -sin(roll) * cos(pitch), y: sin(pitch), z: cos(roll) * cos(pitch))
            if accelerometer {
                let noise = XRCMotionVector(x: .random(in: -0.01...0.01), y: .random(in: -0.01...0.01), z: .random(in: -0.01...0.01))
                append(XRCMotionVector(x: up.x + noise.x, y: up.y + noise.y, z: up.z + noise.z), at: now, to: \.accelerations)
                simulatedOrientation = XRCOrientation(
                    position: Self.nearestPosition(up), pitch: pitch * 180 / .pi,
                    roll: atan2(-up.x, up.z) * 180 / .pi, isStill: false, up: up, measuredAt: now)
            } else {
                let rollRate = 70 * 0.6 * cos(t * 0.6)
                let pitchRate = 25 * 0.37 * cos(t * 0.37)
                append(XRCMotionVector(x: pitchRate, y: rollRate, z: .random(in: -1...1)), at: now, to: \.rotationRates)
            }
            step += 1
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private static func nearestPosition(_ up: XRCMotionVector) -> XRCOrientation.Position {
        let limit = cos(30 * Double.pi / 180)
        if up.z > limit { return .faceUp }
        if -up.z > limit { return .faceDown }
        if -up.x > limit { return .leftSideUp }
        if up.x > limit { return .rightSideUp }
        if up.y > limit { return .upright }
        if -up.y > limit { return .upsideDown }
        return .undetermined
    }
}
