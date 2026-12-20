#if os(iOS)
import Foundation
import Observation
import XRCKit

/// Rotation Lab, a page of the Motion tab: the angle the remote has turned around the vertical since a
/// reference, its rotation speed, and the turns XRCKit's ``XRCTurnDetector`` recognizes in the same readings,
/// with their direction, size and angle. Everything comes from XRCKit's public motion streams.
///
/// It works only while its page is shown in the Motion tab, the app in the foreground and the dashboard not
/// covered or closed (``isActive``, set by ``XRCDashboardModel/activityChanged()``). Meanwhile the rest of the
/// Motion tab does no work of its own (``MotionMonitor/isActive`` is false), and its switches are left as the
/// user set them. The lab opens both sensor streams itself and ends them when it stops; nothing is started
/// during an exclusive operation. Each start is a new reference: the remote may have moved meanwhile. The
/// results stay until they are cleared.
@MainActor
@Observable
final class RotationLabModel {
    enum Calibration: Equatable {
        /// The gyroscope's offset isn't measured yet: keep the remote still for a second.
        case measuring
        /// The offset is measured: the angle follows turns.
        case ready
    }

    /// A turn under way: from the moment the speed around the vertical exceeds the detector's start rate.
    struct Gesture: Equatable {
        var direction: XRCTurn.Direction
        /// Degrees turned so far, positive.
        var angle: Double
    }

    /// A turn the detector recognized.
    struct Result: Identifiable, Equatable {
        let id: Int
        let date: Date
        let turn: XRCTurn

        var direction: XRCTurn.Direction { turn.direction }
        var size: XRCTurn.Size { turn.size }
        var angle: Double { turn.angle }
        var duration: Duration { turn.duration }
    }

    /// Turns recognized since the results were last cleared, by direction.
    struct Counts: Equatable {
        var clockwise = 0
        var counterclockwise = 0
    }

    /// Results kept, newest first.
    static let resultCapacity = 50
    /// The smallest change of ``angle`` published, in degrees: Motion's figure resolution.
    static let angleResolution = MotionMonitor.attitudeResolution

    let remote: XRCRemote
    let log: EventLog

    /// Whether the lab's page is pushed in the Motion tab, written by the page's navigation. Switching tabs,
    /// the background or a cover don't change it: they make the lab inactive (``isActive``) instead.
    var isShown = false {
        didSet { if isShown != oldValue { onShownChange?() } }
    }
    /// The page is shown and the Motion tab in use: set only by ``XRCDashboardModel/activityChanged()``.
    private(set) var isActive = false
    /// Whether the lab's sensor streams are open now.
    private(set) var isRunning = false

    /// Degrees turned clockwise seen from above since the reference, not wrapped. Published when it changes by
    /// ``angleResolution`` or more.
    private(set) var angle: Double = 0
    /// Changes when the reference does (reset, restart, reconnection): a dial animates a change of ``angle``
    /// within an epoch, and jumps to it across epochs.
    private(set) var referenceEpoch = 0
    /// The rotation speed around the vertical, °/s, clockwise positive; published when its rounded value changes.
    private(set) var rate: Double = 0
    private(set) var isStill = false
    private(set) var calibration = Calibration.measuring
    private(set) var current: Gesture?
    /// Recognized turns, newest first, at most ``resultCapacity``.
    private(set) var results: [Result] = []
    private(set) var counts = Counts()

    /// The detector's thresholds: XRCKit's presets. Applies at once, also while running.
    var sensitivity = MotionMonitor.TurnProfile.standard {
        didSet {
            guard sensitivity != oldValue else { return }
            detector.settings = sensitivity.settings
            record(.motion, "Rotation Lab sensitivity: \(sensitivity.title)")
        }
    }

    /// The dashboard's ``XRCDashboardModel/exclusiveOperation``, from ``MotionMonitor``: the lab doesn't start
    /// while it is set; running, it goes on.
    private(set) var exclusiveOperation: String?

    /// Why the lab can't measure now, if it can't.
    var unavailableReason: String? {
        if let exclusiveOperation, !isRunning { return exclusiveOperation }
        guard remote.connectionState == .connected else { return "Not connected" }
        if let device = remote.device {
            if !device.capabilities.supports(.accelerometer) { return "This remote has no accelerometer" }
            if !device.capabilities.supports(.gyroscope) { return "This remote has no gyroscope" }
        }
        return nil
    }

    /// Degrees, from −180 to 180.
    var wrappedAngle: Double {
        let wrapped = angle.truncatingRemainder(dividingBy: 360)
        if wrapped > 180 { return wrapped - 360 }
        if wrapped <= -180 { return wrapped + 360 }
        return wrapped
    }

    /// Called when ``isShown`` changes: the dashboard reconciles what runs.
    @ObservationIgnored var onShownChange: (@MainActor () -> Void)?

    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var engine = RotationAngleEngine()
    @ObservationIgnored private var detector = XRCTurnDetector()
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// Incremented each time the streams start or end. A cancelled stream still delivers what it buffered:
    /// each loop drops it (cancelled task, older number).
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var knownRestarts = 0
    @ObservationIgnored private var nextID = 0
    /// Where the turn under way started, on the engine's angle, and when the speed last fell below the end rate.
    @ObservationIgnored private var gestureStart: Double?
    @ObservationIgnored private var quietSince: ContinuousClock.Instant?

    init(remote: XRCRemote, log: EventLog) {
        self.remote = remote
        self.log = log
    }

    deinit {
        for task in tasks { task.cancel() }
    }

    // MARK: Actions

    /// Makes the remote's current heading the reference, 0°.
    func reset() {
        engine.reset()
        gestureStart = nil
        current = nil
        publish(newReference: true)
        record(.motion, "Rotation Lab reset", details: ["New reference: 0°"])
    }

    func clearResults() {
        results = []
        counts = Counts()
    }

    // MARK: Activity (MotionMonitor and the dashboard)

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        reconcile(reason: "Page not shown or Motion tab not in use: sensors released", reportsRefusal: true)
    }

    func setExclusiveOperation(_ operation: String?) {
        guard operation != exclusiveOperation else { return }
        exclusiveOperation = operation
        reconcile(reason: nil)
    }

    /// The dashboard closed: the streams end, nothing starts again, nothing more is logged.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        reconcile(reason: nil)
    }

    /// Starts the streams if the lab should run and doesn't, ends them if it runs and shouldn't.
    private func reconcile(reason: String?, reportsRefusal: Bool = false) {
        let shouldRun = isActive && !isClosed && (isRunning || exclusiveOperation == nil)
        if shouldRun, !isRunning {
            start()
        } else if !shouldRun, isRunning {
            stop()
            record(.motion, "Rotation Lab paused", details: [reason ?? (isClosed ? "Closed" : "Stopped")])
        } else if reportsRefusal, isActive, !isRunning, !isClosed, let exclusiveOperation {
            record(.failure, "Rotation Lab refused", details: [exclusiveOperation])
        }
    }

    private func start() {
        generation += 1
        let generation = generation
        engine = RotationAngleEngine()
        detector = XRCTurnDetector(settings: sensitivity.settings)
        knownRestarts = 0
        gestureStart = nil
        current = nil
        publish(newReference: true)
        let accelerations = remote.motion.accelerations()
        let rates = remote.motion.rotationRates()
        tasks = [
            Task { [weak self] in
                for await sample in accelerations {
                    guard !Task.isCancelled, let self, self.generation == generation else { return }
                    receivedAcceleration(sample)
                }
            },
            Task { [weak self] in
                for await sample in rates {
                    guard !Task.isCancelled, let self, self.generation == generation else { return }
                    receivedRotationRate(sample)
                }
            },
        ]
        isRunning = true
        if hasStarted {
            record(.motion, "Rotation Lab resumed", details: ["New reference: the remote may have moved meanwhile"])
        } else {
            record(.motion, "Rotation Lab started", details: ["Sensitivity: \(sensitivity.title)"])
        }
        hasStarted = true
    }

    /// Ending the streams lets XRCKit turn the sensors off when nothing else needs them. Results are kept.
    private func stop() {
        generation += 1
        for task in tasks { task.cancel() }
        tasks = []
        isRunning = false
        gestureStart = nil
        current = nil
        if rate != 0 { rate = 0 }
    }

    // MARK: Readings

    private func receivedAcceleration(_ sample: XRCMotionSample) {
        engine.acceleration(sample)
        detector.acceleration(sample)
        publish(newReference: false)
    }

    private func receivedRotationRate(_ sample: XRCMotionSample) {
        engine.rotationRate(sample)
        let turn = detector.rotationRate(sample)
        publish(newReference: false)
        followGesture(at: sample.receivedAt)
        if let turn { recognized(turn) }
    }

    /// Follows the turn under way on the dial's angle, with the detector's start and end rates.
    private func followGesture(at instant: ContinuousClock.Instant) {
        let settings = sensitivity.settings
        let speed = abs(engine.rate)
        if let start = gestureStart {
            if speed < settings.endRate {
                let since = quietSince ?? instant
                quietSince = since
                // The detector reports a turn `endHold` after the remote stops: past that, it rejected it.
                if since.duration(to: instant) > settings.endHold + .milliseconds(300) {
                    endGesture()
                    return
                }
            } else {
                quietSince = nil
            }
            let turned = engine.angle - start
            let next = Gesture(direction: turned >= 0 ? .clockwise : .counterclockwise, angle: abs(turned))
            if current.map({ $0.direction != next.direction || abs($0.angle - next.angle) >= Self.angleResolution }) ?? true {
                current = next
            }
        } else if engine.isCalibrated, speed >= settings.startRate {
            gestureStart = engine.angle
            quietSince = nil
            current = Gesture(direction: engine.rate >= 0 ? .clockwise : .counterclockwise, angle: 0)
        }
    }

    private func endGesture() {
        gestureStart = nil
        quietSince = nil
        current = nil
    }

    private func recognized(_ turn: XRCTurn) {
        endGesture()
        results.insert(Result(id: nextID, date: .now, turn: turn), at: 0)
        nextID += 1
        if results.count > Self.resultCapacity { results.removeLast(results.count - Self.resultCapacity) }
        switch turn.direction {
        case .clockwise: counts.clockwise += 1
        case .counterclockwise: counts.counterclockwise += 1
        }
        record(.motion, "Rotation Lab turn: \(turn)",
               details: [String(format: "%.0f° in %.2f s", turn.angle, Self.seconds(turn.duration)),
                         String(format: "peak %.0f °/s", turn.peakRate),
                         String(format: "flatness %.2f", turn.flatness)])
    }

    /// Publishes what changed visibly. A new reference, or the engine starting again after a long interruption,
    /// changes the epoch.
    private func publish(newReference: Bool) {
        var epochChanged = newReference
        if engine.restarts != knownRestarts {
            knownRestarts = engine.restarts
            epochChanged = true
            gestureStart = nil
            current = nil
        }
        let nextAngle = engine.angle
        if epochChanged {
            referenceEpoch += 1
            angle = nextAngle
        } else if abs(nextAngle - angle) >= Self.angleResolution {
            angle = nextAngle
        }
        let nextRate = engine.rate.rounded()
        if nextRate != rate { rate = nextRate }
        if isStill != engine.isStill { isStill = engine.isStill }
        let nextCalibration: Calibration = engine.isCalibrated ? .ready : .measuring
        if calibration != nextCalibration { calibration = nextCalibration }
    }

    /// Appends to the log, unless the dashboard was closed.
    private func record(_ category: LogEntry.Category, _ title: String, details: [String] = []) {
        guard !isClosed else { return }
        log.append(category, title, details: details)
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
#endif
