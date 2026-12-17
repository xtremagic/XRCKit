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
    /// Asks XRCKit for accelerometer readings (and the orientation computed from them).
    var isAccelerometerOn = false {
        didSet { if isAccelerometerOn != oldValue { accelerometerChanged() } }
    }
    /// Asks XRCKit for gyroscope readings.
    var isGyroscopeOn = false {
        didSet { if isGyroscopeOn != oldValue { gyroscopeChanged() } }
    }

    /// The thresholds offered for turn recognition (experimental in XRCKit).
    enum TurnProfile: String, CaseIterable, Identifiable {
        case sensitive, standard, strict

        var id: Self { self }
        var title: String { rawValue.capitalized }
        var settings: XRCTurnSettings {
            switch self {
            case .sensitive: .sensitive
            case .standard: .standard
            case .strict: .strict
            }
        }
    }

    /// Asks XRCKit for turns (both sensors).
    var isTurnsOn = false {
        didSet { if isTurnsOn != oldValue { turnsChanged() } }
    }
    var turnProfile = TurnProfile.standard {
        didSet { if turnProfile != oldValue, isTurnsOn { turnsChanged() } }
    }
    /// The latest turns, newest first.
    private(set) var turns: [XRCTurn] = []

    private(set) var accelerations: [Point] = []
    private(set) var rotationRates: [Point] = []

    @ObservationIgnored private var accelerometerTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var gyroscopeTask: Task<Void, Never>?
    @ObservationIgnored private var turnsTask: Task<Void, Never>?
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private let origin = ContinuousClock.now

    init(remote: XRCRemote, log: EventLog) {
        self.remote = remote
        self.log = log
    }

    deinit {
        // Ending the streams lets XRCKit turn the sensors off.
        for task in accelerometerTasks { task.cancel() }
        gyroscopeTask?.cancel()
        turnsTask?.cancel()
    }

    // MARK: What the views show

    var acceleration: XRCMotionVector? { remote.motion.acceleration?.value }
    var rotationRate: XRCMotionVector? { remote.motion.rotationRate?.value }
    var orientation: XRCOrientation? { remote.motion.orientation }
    var accelerometerState: XRCSensorState { remote.motion.accelerometerState }
    var gyroscopeState: XRCSensorState { remote.motion.gyroscopeState }
    var accelerometerRate: Double? { remote.motion.accelerometerRate }
    var gyroscopeRate: Double? { remote.motion.gyroscopeRate }

    /// The start of the charts' time axis.
    var windowStart: Double { max(0, (accelerations.last?.time ?? rotationRates.last?.time ?? 0) - Self.window) }

    // MARK: Streams

    private func accelerometerChanged() {
        for task in accelerometerTasks { task.cancel() }
        accelerometerTasks = []
        accelerations = []
        log.append(.motion, isAccelerometerOn ? "Accelerometer requested" : "Accelerometer released")
        guard isAccelerometerOn else { return }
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
        let readings = remote.motion.rotationRates()
        gyroscopeTask = Task { [weak self] in
            for await sample in readings { self?.append(sample.value, at: sample.receivedAt, to: \.rotationRates) }
        }
    }

    private func turnsChanged() {
        turnsTask?.cancel()
        turnsTask = nil
        log.append(.motion, isTurnsOn ? "Turns requested (\(turnProfile.title))" : "Turns released")
        guard isTurnsOn else { return }
        let stream = remote.motion.turns(settings: turnProfile.settings)
        turnsTask = Task { [weak self] in
            for await turn in stream {
                guard let self else { return }
                turns.insert(turn, at: 0)
                if turns.count > 5 { turns.removeLast() }
                log.append(.motion, "Turn: \(turn)",
                           details: [String(format: "peak %.0f °/s", turn.peakRate),
                                     String(format: "flatness %.2f", turn.flatness)])
            }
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
}
