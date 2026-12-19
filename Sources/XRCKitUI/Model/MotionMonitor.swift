#if os(iOS)
import Foundation
import Observation
import simd
import XRCKit

/// The Motion tab's state: which sensors the user turned on, and a short history of readings for the
/// charts. Everything comes from XRCKit's public streams; nothing is measured while both switches are off.
///
/// The switches (``isAccelerometerOn``, ``isGyroscopeOn``, ``isTurnsOn``, ``turnProfile``) are the user's
/// choice and only the user changes them. The streams run only while the tab is in use (``isActive``), the
/// switch is on and the dashboard is open; nothing is started during an exclusive operation. Leaving the tab
/// ends the streams, so XRCKit turns a sensor off when no other part of the app needs it; coming back starts
/// them again. ``reconcile()`` compares what should run with what runs, and only changes the difference.
///
/// Coming back after a pause, the figure starts again from gravity like at the first reading: the remote may
/// have moved meanwhile and nothing measured it. Its current heading becomes the reference (as with
/// ``resetOrientation()``), Turned starts from 0, and the gyroscope's offset is measured again at the first
/// rest (Calibrating…). The charts start empty; the recognized turns stay.
///
/// Only the accelerometer restarting (its switch) while the gyroscope keeps running on the same connection is
/// different: the figure starts again from gravity the same way, but the gyroscope's measured offset is kept, so
/// there is no new calibration. It is measured again after anything that makes it unreliable: a disconnection,
/// another remote, a gap in the gyroscope's readings, the gyroscope's own stop, both sensors stopped (the tab
/// left, the background, Rotation Lab).
///
/// Every reading reaches the figure's estimator and the charts' history. What the views show of the readings
/// is published at most 10 times per second (``display``, ``chartHistory``), and a text only when it changes;
/// the user's actions, what appears or goes, the position, Still and Calibrating… are shown at once.
///
/// While the figure gets ready, ``Readout/status`` says why, from the engine's own state: Initializing… from the
/// switch until the needed readings arrive, Calibrating… only while the gyroscope's offset is really being
/// measured. Neither while a sensor waits for the remote, has failed, or the tab isn't in use. When XRCKit
/// reports a sensor on but its readings don't come for ``noDataTimeout``, Initializing… becomes
/// ``Readout/Status/noData(_:)``, until the first reading.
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
    /// The user's choice: accelerometer readings (and the orientation computed from them) while the tab is used.
    var isAccelerometerOn = false {
        didSet {
            guard isAccelerometerOn != oldValue else { return }
            if isAccelerometerOn, refusesStart("Accelerometer") { isAccelerometerOn = false; return }
            record(.motion, isAccelerometerOn ? "Accelerometer requested" : "Accelerometer released")
            reconcile()
            refreshDisplay(immediately: true)
        }
    }
    /// The user's choice: gyroscope readings while the tab is used.
    var isGyroscopeOn = false {
        didSet {
            guard isGyroscopeOn != oldValue else { return }
            if isGyroscopeOn, refusesStart("Gyroscope") { isGyroscopeOn = false; return }
            record(.motion, isGyroscopeOn ? "Gyroscope requested" : "Gyroscope released")
            reconcile()
            refreshDisplay(immediately: true)
        }
    }
    /// Whether the Motion tab is the one in use: set only by ``XRCDashboardModel/activityChanged()``. While it is
    /// false nothing runs for this tab, and the switches keep the user's choice. False while Rotation Lab's page
    /// is shown: the lab is then the tab's one consumer of the sensors (see ``rotationLab``).
    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            let wasRunning = isRunning
            reconcile()
            if !isActive { chartHistory.suspend() }
            refreshDisplay(immediately: true)
            if wasRunning, !isRunning {
                record(.motion, "Motion paused", details: [rotationLab.isShown
                    ? "Rotation Lab shown: sensors released for it, switches kept"
                    : "Tab not in use: sensors released, switches kept"])
            } else if !wasRunning, isRunning {
                record(.motion, "Motion resumed")
            }
        }
    }
    /// The dashboard's ``XRCDashboardModel/exclusiveOperation``: nothing is turned on while it is set; what is
    /// on stays on. What waited starts when it ends.
    var exclusiveOperation: String? {
        didSet {
            if exclusiveOperation != oldValue {
                reconcile()
                rotationLab.setExclusiveOperation(exclusiveOperation)
                // What waited may have started: the status follows.
                refreshDisplay(immediately: true)
            }
        }
    }
    /// Set by ``XRCDashboardModel/close()``: the streams end, nothing is turned on again, and nothing more is
    /// written to the log, which a new model may continue.
    @ObservationIgnored var isClosed = false {
        didSet {
            if isClosed {
                rotationLab.close()
                reconcile()
                chartHistory.suspend()
                cancelPendingDisplay()
                watchSilence()
            }
        }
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

    /// The user's choice: turns from XRCKit (both sensors) while the tab is used.
    var isTurnsOn = false {
        didSet {
            guard isTurnsOn != oldValue else { return }
            if isTurnsOn, refusesStart("Turns") { isTurnsOn = false; return }
            record(.motion, isTurnsOn ? "Turns requested (\(turnProfile.title))" : "Turns released")
            reconcile()
        }
    }
    var turnProfile = TurnProfile.standard {
        didSet {
            guard turnProfile != oldValue, isTurnsOn else { return }
            // Changing the settings starts a new stream: not while the app needs the remote to itself.
            if refusesStart("Turn settings") { turnProfile = oldValue; return }
            record(.motion, "Turns requested (\(turnProfile.title))")
            reconcile()
        }
    }
    /// The latest turns, newest first.
    private(set) var turns: [XRCTurn] = []

    /// Every reading kept for the charts, which observe ``chartHistory``'s frames (at most 10 per second).
    let chartHistory: MotionChartHistory
    /// The accelerometer readings kept, oldest first, unthrottled: for tests.
    var accelerations: [Point] { chartHistory.points(.accelerometer) }
    /// The gyroscope readings kept, oldest first, unthrottled: for tests.
    var rotationRates: [Point] { chartHistory.points(.gyroscope) }
    /// The remote's attitude for the 3D figure: tilt from the accelerometer, turns from the gyroscope. Published
    /// when it changes visibly.
    private(set) var attitude: RemoteAttitude? {
        didSet {
            // The figure appears or goes: its texts with it.
            if (attitude == nil) != (oldValue == nil) { refreshDisplay(immediately: true) }
        }
    }
    /// The texts shown of the readings, at most 10 times per second: see ``Readout``.
    let display = Display()
    /// Rotation Lab, the tab's page for rotation angles and turn detection, on the same remote and log.
    let rotationLab: RotationLabModel

    @ObservationIgnored private var accelerometerTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var gyroscopeTask: Task<Void, Never>?
    @ObservationIgnored private var turnsTask: Task<Void, Never>?
    /// The settings of the running turns stream.
    @ObservationIgnored private var runningTurnProfile: TurnProfile?
    /// Incremented each time a sensor's streams start or end. A cancelled stream still delivers what it
    /// buffered: each loop drops it (cancelled task, older number).
    @ObservationIgnored private var accelerometerGeneration = 0
    @ObservationIgnored private var gyroscopeGeneration = 0
    @ObservationIgnored private var turnsGeneration = 0
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private let origin = ContinuousClock.now
    @ObservationIgnored private var estimator = RemoteAttitudeEstimator()
    @ObservationIgnored private let clock: any EventClock
    @ObservationIgnored private var lastDisplayPublication: ContinuousClock.Instant?
    /// The one publication of ``display`` waiting for the end of the interval, if any.
    @ObservationIgnored private var pendingDisplayPublication: Task<Void, Never>?
    /// Counts the observations of ``readout()``'s sources: only the latest one acts when it fires.
    @ObservationIgnored private var displayObservation = 0

    /// `clock` times the publications of the charts and of ``display``; tests pass a virtual clock.
    init(remote: XRCRemote, log: EventLog, clock: any EventClock = SystemEventClock()) {
        self.remote = remote
        self.log = log
        self.clock = clock
        chartHistory = MotionChartHistory(clock: clock)
        rotationLab = RotationLabModel(remote: remote, log: log)
        observeDisplaySources()
    }

    /// Makes the remote's current heading the figure's reference: top away from you lying flat, face toward
    /// you standing. The tilt stays.
    func resetOrientation() {
        guard attitude != nil else { return }
        estimator.resetHeading()
        publishAttitude(force: true)
        refreshDisplay(immediately: true)
        record(.motion, "Orientation reset")
    }

    deinit {
        // Ending the streams lets XRCKit turn the sensors off.
        for task in accelerometerTasks { task.cancel() }
        gyroscopeTask?.cancel()
        turnsTask?.cancel()
        pendingDisplayPublication?.cancel()
        silenceTimer?.cancel()
    }

    // MARK: What the views show

    // The values that change at each reading are read only while the tab is in use: another part of the app
    // reading the sensors doesn't refresh the hidden tab.
    var acceleration: XRCMotionVector? { isActive ? remote.motion.acceleration?.value : nil }
    var rotationRate: XRCMotionVector? { isActive ? remote.motion.rotationRate?.value : nil }
    var orientation: XRCOrientation? { isActive ? remote.motion.orientation : nil }
    var accelerometerState: XRCSensorState { remote.motion.accelerometerState }
    var gyroscopeState: XRCSensorState { remote.motion.gyroscopeState }
    var accelerometerRate: Double? { isActive ? remote.motion.accelerometerRate : nil }
    var gyroscopeRate: Double? { isActive ? remote.motion.gyroscopeRate : nil }

    /// Whether this tab's streams run now.
    var isAccelerometerRunning: Bool { !accelerometerTasks.isEmpty }
    var isGyroscopeRunning: Bool { gyroscopeTask != nil }
    var isTurnsRunning: Bool { turnsTask != nil }
    private var isRunning: Bool { isAccelerometerRunning || isGyroscopeRunning || isTurnsRunning }

    /// The gyroscope's offset at rest, °/s, once measured: the figure's estimator removes it.
    var gyroscopeOffset: SIMD3<Double>? { estimator.isCalibrated ? estimator.offset : nil }

    /// Whether the gyroscope's offset has waited ``stillHintDelay`` of readings or more to be measured: the
    /// remote isn't kept still. Changes only when that answer does, never at each reading.
    private(set) var isCalibrationSlow = false
    /// Readings' time from which the offset has been waiting: the first reading with the figure following the
    /// gyroscope and the offset unknown. Nil otherwise.
    @ObservationIgnored private var calibrationStart: ContinuousClock.Instant?
    /// The estimator's gyroscope interruptions when ``calibrationStart`` was last checked: a gap in the readings
    /// (a vibration on firmware 2.1.x) starts the wait again, as it starts the estimator's window again.
    @ObservationIgnored private var calibrationInterruptions = 0

    /// The wait after which Calibrating… adds "Keep the remote still.": at rest the offset is measured from
    /// readings spanning 0.8 s (``RemoteAttitudeEstimator/Parameters/stillMinimumSpan``) within a window of 1 s,
    /// about 0.9 s after the first gyroscope reading. Twice that means the remote moved meanwhile.
    static let stillHintDelay: Duration = .seconds(2)

    /// How long the figure waits for a sensor XRCKit reports on (`XRCSensorState.on`: the remote acknowledged
    /// the subscription) before saying that no reading comes. The remote sends about 20 readings per second from
    /// the subscription on, so the first one comes within about 0.1 s; 2 s is 40 missed readings, and the
    /// estimator's own limit for an interrupted stream (``RemoteAttitudeEstimator/Parameters/restartGap``).
    /// Counted from the moment XRCKit reports the sensor on, not from the switch: the subscription itself is
    /// bounded by XRCKit (it fails after 10 s).
    static let noDataTimeout: Duration = .seconds(2)
    /// Since when the figure has waited for each sensor's readings with XRCKit reporting the sensor on; nil
    /// while it doesn't wait. A reading starts the wait again.
    @ObservationIgnored private var accelerometerSilence: ContinuousClock.Instant?
    @ObservationIgnored private var gyroscopeSilence: ContinuousClock.Instant?
    /// The one task waiting for the end of the current wait, and its deadline; none while nothing is awaited.
    @ObservationIgnored private var silenceTimer: Task<Void, Never>?
    @ObservationIgnored private var silenceDeadline: ContinuousClock.Instant?
    /// The sensor whose missing readings were logged, until they come or the wait ends.
    @ObservationIgnored private var reportedSilence: MotionChartHistory.Sensor?
    /// Whether a task waits for the end of a wait for readings: for tests.
    var isWaitingForReadings: Bool { silenceTimer != nil }

    /// The connection the gyroscope's offset was measured on, while it is kept across a stop of the
    /// accelerometer alone: see ``RemoteAttitudeEstimator/accelerometerStopped()``.
    private struct OffsetOrigin: Equatable {
        let selection: UUID?
        let lastDisconnection: XRCDisconnection?
        let gyroscopeGeneration: Int
    }
    @ObservationIgnored private var keptOffsetOrigin: OffsetOrigin?
    /// XRCKit's latest disconnection when the estimator's readings started: a reading from a later connection,
    /// however short the interruption, starts the figure again from gravity and measures the offset again.
    @ObservationIgnored private var estimatorConnection: XRCDisconnection?

    // MARK: Display

    /// The texts of the current values, as the views show them. Reads only what is shown: nothing but
    /// ``isActive`` while the tab isn't in use.
    func readout() -> Readout {
        guard isActive, !isClosed else { return Readout() }
        var readout = Readout()
        readout.status = status()
        readout.accelerometerRate = accelerometerRate.map { String(format: "%.1f readings/s", $0) }
        readout.gyroscopeRate = gyroscopeRate.map { String(format: "%.1f readings/s", $0) }
        // The values under a chart, shown only with it.
        if isAccelerometerOn { readout.acceleration = acceleration.map { Readout.Axes($0, unit: "g", format: "%+.3f") } }
        if isGyroscopeOn { readout.rotationRate = rotationRate.map { Readout.Axes($0, unit: "°/s", format: "%+.1f") } }
        guard let attitude else { return readout }
        readout.figure = Readout.Figure(followsTurns: attitude.followsTurns, isCalibrated: attitude.isCalibrated)
        let orientation = orientation
        if let orientation {
            readout.orientation = Readout.Orientation(
                position: orientation.position, isStill: orientation.isStill,
                pitch: String(format: "%+.0f°", orientation.pitch),
                roll: orientation.roll.map { String(format: "%+.0f°", $0) } ?? "Undefined near vertical")
        }
        readout.turned = turnedLine(attitude)
        readout.turnSpeed = turnSpeedLine(attitude)
        let position = orientation?.position.title ?? "Undetermined"
        readout.figureDescription = attitude.followsTurns && attitude.isCalibrated
            ? "\(position), turned \(Int(attitude.turned.rounded())) degrees" : position
        return readout
    }

    /// Why the figure isn't fully usable yet, if it is getting ready; nil when it is, and while nothing can
    /// make progress (a sensor waiting for the remote, refused, failed, or not running for this tab): then the
    /// sensors' states say why.
    private func status() -> Readout.Status? {
        guard isAccelerometerRunning, accelerometerState.isReceiving else { return nil }
        // The figure needs gravity first.
        guard let attitude else { return initializing(.accelerometer) }
        guard isGyroscopeRunning, gyroscopeState.isReceiving, accelerometerState == .on else { return nil }
        // Gravity is shown; the gyroscope's readings haven't arrived yet.
        guard attitude.followsTurns else { return initializing(.gyroscope) }
        guard attitude.isCalibrated else { return .calibrating(needsStillness: isCalibrationSlow) }
        return nil
    }

    /// Initializing…, or ``Readout/Status/noData(_:)`` once the wait for `sensor` (see ``watchSilence()``) has
    /// lasted ``noDataTimeout``.
    private func initializing(_ sensor: MotionChartHistory.Sensor) -> Readout.Status {
        guard let start = silenceStart(sensor), clock.now - start >= Self.noDataTimeout else { return .initializing }
        return .noData(sensor)
    }

    /// The sensor whose readings the figure waits for while XRCKit reports it on, if any: the cases of
    /// ``status()`` that show Initializing…, without XRCKit's own start (`starting`, which XRCKit bounds).
    private func awaitedSensor() -> MotionChartHistory.Sensor? {
        guard isActive, !isClosed, isAccelerometerRunning else { return nil }
        guard let attitude else { return accelerometerState == .on ? .accelerometer : nil }
        guard isGyroscopeRunning, gyroscopeState == .on, accelerometerState == .on, !attitude.followsTurns else {
            return nil
        }
        return .gyroscope
    }

    private func silenceStart(_ sensor: MotionChartHistory.Sensor) -> ContinuousClock.Instant? {
        sensor == .accelerometer ? accelerometerSilence : gyroscopeSilence
    }

    /// Starts, keeps or ends the wait for the awaited sensor's readings, before each readout: its start is the
    /// first readout that awaits them. At most one task sleeps, until the wait's end, and only while readings
    /// are awaited: none while they come, nor once "no data" is shown.
    private func watchSilence() {
        let awaited = awaitedSensor()
        if awaited != .accelerometer { accelerometerSilence = nil }
        if awaited != .gyroscope { gyroscopeSilence = nil }
        if awaited != reportedSilence { reportedSilence = nil }
        guard let awaited else {
            cancelSilenceTimer()
            return
        }
        let now = clock.now
        let start = silenceStart(awaited) ?? now
        if awaited == .accelerometer { accelerometerSilence = start } else { gyroscopeSilence = start }
        let deadline = start + Self.noDataTimeout
        guard now < deadline else {
            cancelSilenceTimer()
            if reportedSilence != awaited {
                reportedSilence = awaited
                let name = awaited == .accelerometer ? "Accelerometer" : "Gyroscope"
                record(.failure, "No \(name.lowercased()) data", details: [
                    "XRCKit reports the \(name.lowercased()) on; no reading for \(Self.noDataTimeout.milliseconds / 1000) s",
                    "Turn its switch off and on to ask the remote again"])
            }
            return
        }
        guard silenceDeadline != deadline else { return }
        cancelSilenceTimer()
        silenceDeadline = deadline
        silenceTimer = Task { [weak self, clock] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard !Task.isCancelled, let self else { return }
            silenceTimer = nil
            silenceDeadline = nil
            refreshDisplay(immediately: true)
        }
    }

    private func cancelSilenceTimer() {
        silenceTimer?.cancel()
        silenceTimer = nil
        silenceDeadline = nil
    }

    /// A reading of `sensor` came: a wait for it starts again, and its absence, if it was logged, ends.
    private func heard(_ sensor: MotionChartHistory.Sensor) {
        if sensor == .accelerometer {
            if accelerometerSilence != nil { accelerometerSilence = nil }
        } else if gyroscopeSilence != nil {
            gyroscopeSilence = nil
        }
        if reportedSilence == sensor {
            reportedSilence = nil
            record(.motion, sensor == .accelerometer ? "Accelerometer readings received" : "Gyroscope readings received")
        }
    }

    /// Degrees turned around the vertical since the reference, from the gyroscope.
    private func turnedLine(_ attitude: RemoteAttitude) -> Readout.Line {
        guard attitude.followsTurns else { return .note("Needs the gyroscope") }
        guard attitude.isCalibrated else { return .note("Calibrating…") }
        return .measure(String(format: "%+.0f°", attitude.turned))
    }

    /// The rotation speed around the vertical: the gyroscope's reading, offset removed, along the up direction.
    private func turnSpeedLine(_ attitude: RemoteAttitude) -> Readout.Line {
        guard isGyroscopeOn else { return .note("Needs the gyroscope") }
        guard let rate = rotationRate else { return .note("Waiting for readings") }
        guard let offset = gyroscopeOffset else { return .note("Calibrating…") }
        let up = attitude.up
        let speed = (rate.x - offset.x) * up.x + (rate.y - offset.y) * up.y + (rate.z - offset.z) * up.z
        return .measure(abs(speed) < 5 ? "Not turning" : String(format: "%+.0f °/s", speed))
    }

    /// Computes the readout, shows what changed (see ``updateDisplay(_:immediately:)``) and observes its sources
    /// again: XRCKit's values, the attitude, the switches. One observation at a time; it fires once, at the
    /// first change, and comes back here on the main actor.
    private func observeDisplaySources() {
        displayObservation &+= 1
        let observation = displayObservation
        let next = withObservationTracking {
            watchSilence()
            return readout()
        } onChange: { [weak self] in
            let monitor = self
            Task { @MainActor in monitor?.displaySourcesChanged(observation) }
        }
        updateDisplay(next)
    }

    private func displaySourcesChanged(_ observation: Int) {
        guard observation == displayObservation, !isClosed else { return }
        observeDisplaySources()
    }

    /// Shows the current readout now if it changed: for what the user does and what appears or goes.
    private func refreshDisplay(immediately: Bool) {
        watchSilence()
        updateDisplay(readout(), immediately: immediately)
    }

    /// Shows `next` if it differs from what is shown: at once for a transition (see
    /// ``Readout/isTransition(from:)``), for a user action, or ``displayInterval`` after the last publication;
    /// otherwise a single pending publication shows the latest readout at the end of the interval.
    private func updateDisplay(_ next: Readout, immediately: Bool = false) {
        let shown = display.readout
        guard next != shown else {
            cancelPendingDisplay()   // what changed came back: nothing to show
            return
        }
        let now = clock.now
        if immediately || next.isTransition(from: shown)
            || lastDisplayPublication.map({ now - $0 >= Self.displayInterval }) ?? true {
            cancelPendingDisplay()
            lastDisplayPublication = now
            display.show(next)
        } else if pendingDisplayPublication == nil, let last = lastDisplayPublication {
            let deadline = last + Self.displayInterval
            pendingDisplayPublication = Task { [weak self, clock] in
                do { try await clock.sleep(until: deadline) } catch { return }
                guard !Task.isCancelled, let self else { return }
                pendingDisplayPublication = nil
                watchSilence()
                updateDisplay(readout())
            }
        }
    }

    /// Whether a publication of ``display`` waits for the end of the interval.
    var hasPendingDisplayPublication: Bool { pendingDisplayPublication != nil }
    /// The readouts computed for observation so far: for tests and measurements.
    var displayObservationCount: Int { displayObservation }

    private func cancelPendingDisplay() {
        pendingDisplayPublication?.cancel()
        pendingDisplayPublication = nil
    }

    // MARK: Streams

    /// Logs and returns true if `what` can't start now (see ``exclusiveOperation``).
    private func refusesStart(_ what: String) -> Bool {
        if isClosed { return true }
        guard let exclusiveOperation else { return false }
        record(.failure, "\(what) refused", details: [exclusiveOperation])
        return true
    }

    /// Appends to the log, unless the dashboard was closed. A reading a stream delivered before its task was
    /// cancelled can still arrive after ``isClosed`` is set.
    private func record(_ category: LogEntry.Category, _ title: String, details: [String] = []) {
        guard !isClosed else { return }
        log.append(category, title, details: details)
    }

    /// Starts what should run and isn't, ends what runs and shouldn't. Calling it again changes nothing.
    func reconcile() {
        if shouldRun(isAccelerometerOn, running: isAccelerometerRunning) != isAccelerometerRunning {
            if isAccelerometerRunning { stopAccelerometer() } else { startAccelerometer() }
        }
        if shouldRun(isGyroscopeOn, running: isGyroscopeRunning) != isGyroscopeRunning {
            if isGyroscopeRunning { stopGyroscope() } else { startGyroscope() }
        }
        let turnsWanted = shouldRun(isTurnsOn, running: isTurnsRunning)
        if !turnsWanted, isTurnsRunning {
            stopTurns()
        } else if turnsWanted, runningTurnProfile != turnProfile, exclusiveOperation == nil || !isTurnsRunning {
            stopTurns()
            startTurns()
        }
    }

    /// The user wants it, the tab is in use and the dashboard open; during an exclusive operation, only what
    /// already runs.
    private func shouldRun(_ isOn: Bool, running: Bool) -> Bool {
        guard isOn, isActive, !isClosed else { return false }
        return running || exclusiveOperation == nil
    }

    private func startAccelerometer() {
        accelerometerGeneration += 1
        let generation = accelerometerGeneration
        // A new start: the figure starts again from gravity, the charts from empty. The gyroscope's offset is
        // kept only if it was measured on this connection and the gyroscope has run on since.
        chartHistory.clear(.accelerometer)
        if let origin = keptOffsetOrigin, origin == offsetOrigin(), estimator.isOffsetKept, gyroscopeState == .on {
            record(.motion, "Gyroscope offset kept", details: ["Only the accelerometer restarted: no new calibration"])
        } else {
            estimator = RemoteAttitudeEstimator()
        }
        keptOffsetOrigin = nil
        estimatorConnection = remote.lastDisconnection
        attitude = nil
        resetCalibrationWait()
        let readings = remote.motion.accelerations()
        let changes = remote.motion.orientationChanges()
        // Two streams, one Bluetooth subscription: XRCKit shares it.
        accelerometerTasks = [
            Task { [weak self] in
                for await sample in readings {
                    guard !Task.isCancelled, let self, accelerometerGeneration == generation else { return }
                    receivedAcceleration(sample)
                }
            },
            Task { [weak self] in
                for await orientation in changes {
                    guard !Task.isCancelled, let self, accelerometerGeneration == generation else { return }
                    record(.motion, "Orientation: \(orientation.position)",
                           details: [orientation.isStill ? "still" : "moving",
                                     String(format: "pitch %+.0f°", orientation.pitch)])
                }
            },
        ]
    }

    /// Ending the streams lets XRCKit turn the accelerometer off when nothing else needs it.
    private func stopAccelerometer() {
        accelerometerGeneration += 1
        for task in accelerometerTasks { task.cancel() }
        accelerometerTasks = []
        chartHistory.clear(.accelerometer)
        // The gyroscope runs on, calibrated, for this tab in use: its offset stays (until it proves unreliable).
        if isActive, !isClosed, isGyroscopeRunning, gyroscopeState == .on, estimator.isCalibrated {
            estimator.accelerometerStopped()
            keptOffsetOrigin = offsetOrigin()
        } else {
            estimator = RemoteAttitudeEstimator()
            keptOffsetOrigin = nil
        }
        attitude = nil
        resetCalibrationWait()
    }

    /// What the gyroscope's offset depends on: the remote, its connection, this tab's gyroscope stream.
    private func offsetOrigin() -> OffsetOrigin {
        OffsetOrigin(selection: remote.selection?.id, lastDisconnection: remote.lastDisconnection,
                     gyroscopeGeneration: gyroscopeGeneration)
    }

    private func startGyroscope() {
        gyroscopeGeneration += 1
        let generation = gyroscopeGeneration
        chartHistory.clear(.gyroscope)
        estimator.gyroscopeStopped()
        if !isAccelerometerRunning { estimatorConnection = remote.lastDisconnection }
        publishAttitude(force: true)
        resetCalibrationWait()
        let readings = remote.motion.rotationRates()
        gyroscopeTask = Task { [weak self] in
            for await sample in readings {
                guard !Task.isCancelled, let self, gyroscopeGeneration == generation else { return }
                receivedRotationRate(sample)
            }
        }
    }

    private func stopGyroscope() {
        gyroscopeGeneration += 1
        gyroscopeTask?.cancel()
        gyroscopeTask = nil
        chartHistory.clear(.gyroscope)
        if isAccelerometerRunning {
            estimator.gyroscopeStopped()
        } else {
            // Neither sensor runs: nothing will follow the remote, the offset is measured again.
            estimator = RemoteAttitudeEstimator()
            keptOffsetOrigin = nil
        }
        publishAttitude(force: true)
        resetCalibrationWait()
    }

    private func startTurns() {
        turnsGeneration += 1
        let generation = turnsGeneration
        runningTurnProfile = turnProfile
        let stream = remote.motion.turns(settings: turnProfile.settings)
        turnsTask = Task { [weak self] in
            for await turn in stream {
                guard !Task.isCancelled, let self, !isClosed, turnsGeneration == generation else { return }
                turns.insert(turn, at: 0)
                if turns.count > 5 { turns.removeLast() }
                record(.motion, "Turn: \(turn)",
                       details: [String(format: "peak %.0f °/s", turn.peakRate),
                                 String(format: "flatness %.2f", turn.flatness)])
            }
        }
    }

    private func stopTurns() {
        turnsGeneration += 1
        turnsTask?.cancel()
        turnsTask = nil
        runningTurnProfile = nil
    }

    private func receivedAcceleration(_ sample: XRCMotionSample) {
        heard(.accelerometer)
        restartIfReconnected()
        append(sample.value, at: sample.receivedAt, to: .accelerometer)
        estimator.acceleration(sample)
        publishAttitude()
        updateCalibrationWait(at: sample.receivedAt)
    }

    private func receivedRotationRate(_ sample: XRCMotionSample) {
        heard(.gyroscope)
        restartIfReconnected()
        append(sample.value, at: sample.receivedAt, to: .gyroscope)
        estimator.rotationRate(sample)
        publishAttitude()
        updateCalibrationWait(at: sample.receivedAt)
    }

    /// The connection ended since the estimator's readings started (see ``estimatorConnection``): the remote may
    /// have moved, and it may be another remote; nothing measured either. The figure starts again from gravity
    /// and the gyroscope's offset is measured again, whatever the length of the interruption (the estimator
    /// alone restarts after 2 s without readings).
    private func restartIfReconnected() {
        let connection = remote.lastDisconnection
        guard connection != estimatorConnection else { return }
        estimatorConnection = connection
        let hadState = estimator.attitude != nil || estimator.isCalibrated
        estimator = RemoteAttitudeEstimator()
        keptOffsetOrigin = nil
        publishAttitude()
        resetCalibrationWait()
        if hadState {
            record(.motion, "Motion restarted",
                   details: ["Reconnected: orientation from gravity, gyroscope offset measured again"])
        }
    }

    /// Follows how long the offset has waited, in the readings' time: from the first reading taken while the
    /// figure follows the gyroscope uncalibrated, until it is calibrated or stops following it.
    private func updateCalibrationWait(at time: ContinuousClock.Instant) {
        let isWaiting = estimator.attitude.map { $0.followsTurns && !$0.isCalibrated } ?? false
        if estimator.interruptions != calibrationInterruptions {
            calibrationInterruptions = estimator.interruptions
            calibrationStart = nil
        }
        if !isWaiting {
            calibrationStart = nil
        } else if calibrationStart == nil {
            calibrationStart = time
        }
        let isSlow = calibrationStart.map { time - $0 >= Self.stillHintDelay } ?? false
        if isSlow != isCalibrationSlow { isCalibrationSlow = isSlow }
    }

    private func resetCalibrationWait() {
        calibrationStart = nil
        calibrationInterruptions = estimator.interruptions
        if isCalibrationSlow { isCalibrationSlow = false }
    }

    /// Publishes the estimator's attitude when it differs visibly from the shown one, so that a remote at rest
    /// doesn't redraw the figure. Keeps the quaternion's sign continuous for the figure's interpolation.
    private func publishAttitude(force: Bool = false) {
        guard var next = estimator.attitude else {
            if attitude != nil { attitude = nil }
            return
        }
        guard let current = attitude else {
            attitude = next
            return
        }
        if simd_dot(next.quaternion, current.quaternion) < 0 { next.quaternion = -next.quaternion }
        let changed = force || next.angle(to: current) >= Self.attitudeResolution
            || abs(next.turned - current.turned) >= Self.attitudeResolution
            || next.followsTurns != current.followsTurns || next.isCalibrated != current.isCalibrated
            || next.isStill != current.isStill
        if changed { attitude = next }
    }

    /// The smallest change of the figure published, in degrees.
    static let attitudeResolution = 0.2

    private func append(_ value: XRCMotionVector, at instant: ContinuousClock.Instant,
                        to sensor: MotionChartHistory.Sensor) {
        let elapsed = instant - origin
        let time = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        chartHistory.append(Point(id: nextID, time: time, value: value), to: sensor)
        nextID += 1
    }
}
extension MotionMonitor {
    /// The shortest time between two publications of ``display``'s numbers.
    static let displayInterval: Duration = .milliseconds(100)

    /// The texts the views show of the readings, computed from the same sources as before: XRCKit's latest
    /// values, the figure's attitude, the switches.
    struct Readout: Equatable {
        /// X, Y and Z with their unit.
        struct Axes: Equatable {
            var x: String
            var y: String
            var z: String

            init(_ vector: XRCMotionVector, unit: String, format: String) {
                x = String(format: format, vector.x) + " " + unit
                y = String(format: format, vector.y) + " " + unit
                z = String(format: format, vector.z) + " " + unit
            }
        }

        /// XRCKit's orientation, as the badges and the Pitch and Roll rows show it.
        struct Orientation: Equatable {
            var position: XRCOrientation.Position
            var isStill: Bool
            var pitch: String
            var roll: String
        }

        /// What the orientation section's structure and footer depend on: the figure is shown, follows turns,
        /// is calibrated.
        struct Figure: Equatable {
            var followsTurns: Bool
            var isCalibrated: Bool
        }

        /// What the figure is waiting for, from the engine's state. See ``MotionMonitor``.
        enum Status: Equatable {
            /// Waiting for the first readings it needs: gravity, then the gyroscope's when it is on.
            case initializing
            /// Measuring the gyroscope's offset at rest; `needsStillness` once that has lasted
            /// ``MotionMonitor/stillHintDelay``.
            case calibrating(needsStillness: Bool)
            /// XRCKit reports the sensor on, but none of the readings the figure waits for came for
            /// ``MotionMonitor/noDataTimeout``. Ends at the first reading.
            case noData(MotionChartHistory.Sensor)
        }

        /// A line that reads either a measure (shown at most 10 times per second) or a note such as Calibrating…
        /// (shown at once when it appears or goes).
        enum Line: Equatable {
            case measure(String)
            case note(String)

            var text: String {
                switch self {
                case .measure(let text), .note(let text): text
                }
            }

            /// What changes at once: a note, or the change from a note to a measure.
            var kind: Line { if case .measure = self { .measure("") } else { self } }
        }

        /// Nil when the figure is ready or nothing can make progress.
        var status: Status?
        var accelerometerRate: String?
        var gyroscopeRate: String?
        var acceleration: Axes?
        var rotationRate: Axes?
        var orientation: Orientation?
        /// `nil` without the figure.
        var figure: Figure?
        /// With the figure only.
        var turned: Line?
        var turnSpeed: Line?
        var figureDescription: String?

        /// Whether `self` differs from `shown` by more than its numbers: something appears or goes, the position
        /// or Still changes, a note appears or goes. Shown at once.
        func isTransition(from shown: Readout) -> Bool {
            status != shown.status
                || (accelerometerRate == nil) != (shown.accelerometerRate == nil)
                || (gyroscopeRate == nil) != (shown.gyroscopeRate == nil)
                || (acceleration == nil) != (shown.acceleration == nil)
                || (rotationRate == nil) != (shown.rotationRate == nil)
                || figure != shown.figure
                || orientation?.position != shown.orientation?.position
                || orientation?.isStill != shown.orientation?.isStill
                || turned?.kind != shown.turned?.kind
                || turnSpeed?.kind != shown.turnSpeed?.kind
                || (figureDescription == nil) != (shown.figureDescription == nil)
        }
    }

    /// What the views observe of ``Readout``, one property per shown text: each changes only when its text
    /// does, so a view showing it is the only one to update.
    @MainActor
    @Observable
    final class Display {
        /// Initializing…, Calibrating… or no data, shown at once.
        private(set) var status: Readout.Status?
        private(set) var accelerometerRate: String?
        private(set) var gyroscopeRate: String?
        private(set) var acceleration: Readout.Axes?
        private(set) var rotationRate: Readout.Axes?
        /// Whether the figure is shown, and its state: the orientation section's rows and footer.
        private(set) var figure: Readout.Figure?
        /// Whether the badges and the Pitch and Roll rows are shown.
        private(set) var hasOrientation = false
        private(set) var position = XRCOrientation.Position.undetermined
        private(set) var isStill = false
        private(set) var pitch = ""
        private(set) var roll = ""
        private(set) var turned = ""
        private(set) var turnSpeed = ""
        private(set) var figureDescription = ""

        /// What is shown.
        @ObservationIgnored private(set) var readout = Readout()
        /// Publications so far: for tests and measurements.
        @ObservationIgnored private(set) var publicationCount = 0

        func show(_ next: Readout) {
            guard next != readout else { return }
            readout = next
            publicationCount += 1
            update(\.status, next.status)
            update(\.accelerometerRate, next.accelerometerRate)
            update(\.gyroscopeRate, next.gyroscopeRate)
            update(\.acceleration, next.acceleration)
            update(\.rotationRate, next.rotationRate)
            update(\.figure, next.figure)
            update(\.hasOrientation, next.orientation != nil)
            if let orientation = next.orientation {
                update(\.position, orientation.position)
                update(\.isStill, orientation.isStill)
                update(\.pitch, orientation.pitch)
                update(\.roll, orientation.roll)
            }
            if let turned = next.turned { update(\.turned, turned.text) }
            if let turnSpeed = next.turnSpeed { update(\.turnSpeed, turnSpeed.text) }
            if let figureDescription = next.figureDescription { update(\.figureDescription, figureDescription) }
        }

        /// Assigns only a different value: an equal one would still update the views that read it.
        private func update<Value: Equatable>(_ property: ReferenceWritableKeyPath<Display, Value>, _ value: Value) {
            if self[keyPath: property] != value { self[keyPath: property] = value }
        }
    }
}

private extension XRCSensorState {
    /// Readings arrive, or are about to: XRCKit is turning the notifications on, or they are on.
    var isReceiving: Bool { self == .starting || self == .on }
}
#endif
