#if DEBUG
import Foundation
import Observation
import UIKit
import XRCKit

/// EXPERIMENTAL, Debug only. Runs the guided calibration campaign: for each measurement, waits until the
/// remote is still and makes its position 0°, a countdown, still readings, the start beep, the gesture, the
/// stop beep, still readings, an automatic save, then the next one. A live dial follows the remote (its angle
/// hidden during the gesture in independent validation). Records every gesture whatever the detector decides;
/// sends nothing to the remote (no vibration, no command) while it runs.
@MainActor
@Observable
final class CalibrationSession {
    enum Phase: Equatable {
        case overview
        case waitingForReadings
        /// Waiting for the remote to be still, to set 0°.
        case settling
        case countdown(Int)
        case holdBefore
        case gesture
        case holdAfter
        case returning
        case problem([String])
        case seriesSummary(Int)
        case paused
        case finished

        var isRecording: Bool { self == .holdBefore || self == .gesture || self == .holdAfter }
    }

    let remote: XRCRemote
    let log: EventLog
    let kind: CalibrationKind
    let store: CalibrationStore

    private(set) var campaign: CalibrationCampaign?
    private(set) var phase: Phase = .overview
    private(set) var phaseStart = Date.now
    private(set) var phaseDuration: Double = 0
    /// The measurement under way, or the next one.
    private(set) var step: CalibrationPlan.Step?
    private(set) var lastMeasurement: CalibrationMeasurement?
    private(set) var unfinished: [CalibrationCampaign] = []
    private(set) var storeError: String?
    /// Readings received in the current recording.
    private(set) var recordedCount = 0

    /// Mode of the next new campaign; a resumed campaign keeps its own.
    var mode: CalibrationMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }
    var guidanceSettings: CalibrationGuidanceSettings {
        didSet { UserDefaults.standard.set(guidanceSettings.tolerance, forKey: Self.toleranceKey) }
    }
    /// The live dial: degrees from the 0° set before the measurement, positive clockwise; nil until set.
    private(set) var dialAngle: Double?
    /// The dial's angle at the last stop signal.
    private(set) var angleAtStop: Double?

    /// The mode of the campaign under way.
    var runningMode: CalibrationMode { campaign?.mode ?? mode }

    /// The requested angle of the current step, positive clockwise; nil for other gestures.
    var target: Double? {
        guard let step, step.gesture == .rotation, let angle = step.angle else { return nil }
        return step.direction == .clockwise ? angle : -angle
    }

    /// Told of every phase change with the step's target: lets a virtual remote act out the gestures.
    @ObservationIgnored var phaseObserver: (@MainActor (Phase, Double?) -> Void)?

    private static let modeKey = "XRCDemo.calibration.mode"
    private static let toleranceKey = "XRCDemo.calibration.tolerance"

    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var streamTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var recording: [CalibrationMeasurement.RawSample]?
    @ObservationIgnored private var recordingStart: ContinuousClock.Instant?
    @ObservationIgnored private var recordingDate = Date.now
    @ObservationIgnored private var recordingMonotonic: Double = 0
    @ObservationIgnored private var notes: [String] = []
    @ObservationIgnored private var lastGyroscope: ContinuousClock.Instant?
    @ObservationIgnored private var replacing: UUID?
    @ObservationIgnored private var idleTimerWasDisabled: Bool?
    @ObservationIgnored private let sounds = CalibrationSounds()
    @ObservationIgnored private let clockStart = ContinuousClock.now
    @ObservationIgnored private var dialTracker = RelativeOrientationTracker()
    @ObservationIgnored private var stillness = StillnessDetector()
    @ObservationIgnored private var guide: TargetGuide?
    @ObservationIgnored private var zeroTime: Double?
    @ObservationIgnored private var zeroOffset: Double = 0
    @ObservationIgnored private var dialPoints: [CalibrationGuidance.DialPoint] = []
    @ObservationIgnored private var reached: [Double] = []

    init(remote: XRCRemote, log: EventLog, kind: CalibrationKind, store: CalibrationStore = CalibrationStore()) {
        self.remote = remote
        self.log = log
        self.kind = kind
        self.store = store
        mode = UserDefaults.standard.string(forKey: Self.modeKey).flatMap(CalibrationMode.init(rawValue:)) ?? .guided
        var settings = CalibrationGuidanceSettings()
        let tolerance = UserDefaults.standard.double(forKey: Self.toleranceKey)
        if CalibrationGuidanceSettings.toleranceRange.contains(tolerance) { settings.tolerance = tolerance }
        guidanceSettings = settings
        refresh()
    }

    deinit {
        runner?.cancel()
        for task in streamTasks { task.cancel() }
    }

    var isActive: Bool { phase != .overview }

    /// Whether a measurement can be repeated now: the last one saved, before the next one records.
    var canRepeatLast: Bool {
        guard lastRetainedEntry != nil else { return false }
        switch phase {
        case .returning, .settling, .countdown, .waitingForReadings, .problem, .seriesSummary, .paused, .finished:
            return true
        default:
            return false
        }
    }

    func refresh() {
        unfinished = store.campaigns(kind).filter { $0.finished == nil }
    }

    // MARK: Campaign

    func startNewCampaign() {
        let campaign = CalibrationCampaign(kind: kind, versions: .current(firmware: remote.device?.firmwareVersion),
                                           settings: CalibrationSettings(), mode: mode)
        self.campaign = campaign
        persist()
        log.append(.motion, "Calibration campaign started",
                   details: [campaign.folder, mode.title, "\(CalibrationPlan.steps.count) measurements"])
        begin()
    }

    /// Campaigns started before the dial existed can't be resumed: their measurements were turned blind.
    func resume(_ campaign: CalibrationCampaign) {
        guard campaign.mode != nil else { return }
        self.campaign = campaign
        log.append(.motion, "Calibration campaign resumed",
                   details: [campaign.folder, "\(campaign.retainedCount) of \(CalibrationPlan.steps.count) done"])
        begin()
    }

    func pause() {
        guard isActive, phase != .paused, phase != .finished, phase != .overview else { return }
        runner?.cancel()
        runner = nil
        discardRecording()
        set(.paused, duration: 0)
        log.append(.motion, "Calibration paused")
    }

    func resumeRunning() {
        guard phase == .paused || phase == .waitingForReadings else { return }
        run()
    }

    /// Repeats the last saved measurement: it stays on file, marked as replaced.
    func repeatLast() {
        guard canRepeatLast, var campaign, let entry = lastRetainedEntry,
              let index = campaign.entries.firstIndex(where: { $0.id == entry.id }) else { return }
        runner?.cancel()
        runner = nil
        discardRecording()
        campaign.entries[index].retained = false
        campaign.finished = nil
        self.campaign = campaign
        replacing = entry.id
        persist()
        log.append(.motion, "Calibration: repeating measurement \(entry.series).\(entry.index)")
        if idleTimerWasDisabled == nil { activate() }
        run()
    }

    /// After a problem: keeps the measurement and goes on.
    func keepAndContinue() {
        guard case .problem = phase else { return }
        afterMeasurement()
    }

    func startNextSeries() {
        guard case .seriesSummary = phase else { return }
        run()
    }

    /// Leaves the campaign: pauses it (it can be resumed) and stops streams, sounds and the awake screen.
    func leave() {
        if phase != .finished { pause() }
        deactivate()
        refresh()
        if phase == .paused || phase == .finished { phase = .overview }
    }

    // MARK: Running

    private func begin() {
        activate()
        run()
    }

    private func activate() {
        if idleTimerWasDisabled == nil {
            idleTimerWasDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        sounds.activate()
        startStreams()
    }

    private func deactivate() {
        runner?.cancel()
        runner = nil
        for task in streamTasks { task.cancel() }
        streamTasks = []
        sounds.deactivate()
        if let idleTimerWasDisabled {
            UIApplication.shared.isIdleTimerDisabled = idleTimerWasDisabled
            self.idleTimerWasDisabled = nil
        }
    }

    /// Both sensors stream for the whole campaign: no Bluetooth command between measurements.
    private func startStreams() {
        guard streamTasks.isEmpty else { return }
        let accelerations = remote.motion.accelerations()
        let rates = remote.motion.rotationRates()
        streamTasks = [
            Task { [weak self] in for await sample in accelerations { self?.received(.accelerometer, sample) } },
            Task { [weak self] in for await sample in rates { self?.received(.gyroscope, sample) } },
        ]
    }

    func received(_ sensor: MotionRecording.Sensor, _ sample: XRCMotionSample) {
        updateDial(sensor, sample)
        guard recording != nil, let recordingStart else { return }
        let t = Self.seconds(sample.receivedAt - recordingStart)
        guard t >= 0 else { return }
        recording?.append(.init(sensor: sensor, t: t,
                                chip: [sample.sensorValue.x, sample.sensorValue.y, sample.sensorValue.z],
                                remote: [sample.value.x, sample.value.y, sample.value.z]))
        recordedCount += 1
    }

    private func run() {
        runner?.cancel()
        runner = Task { [weak self] in
            // Cancelled: pause, repeat or leave took over.
            try? await self?.measureAll()
        }
    }

    private func measureAll() async throws {
        while let step = campaign?.nextStep {
            self.step = step
            try await waitForReadings()
            try await settle(minimum: step.index == 1 ? CalibrationPlan.settlingFirst : CalibrationPlan.settling)
            for second in stride(from: CalibrationPlan.countdown, through: 1, by: -1) {
                sounds.play(.tick)
                try await wait(.countdown(second), 1)
            }
            startRecording()
            try await wait(.holdBefore, step.holdBefore)
            sounds.play(.go)
            let start = elapsed()
            if let target { guide = TargetGuide(target: target, settings: guidanceSettings) }
            try await wait(.gesture, step.gestureWindow)
            sounds.play(.stop)
            guide = nil
            let end = elapsed()
            angleAtStop = dialAngle
            try await wait(.holdAfter, step.holdAfter)
            checkConnection()
            try Task.checkCancellation()
            guard let measurement = finishRecording(step: step, start: start, end: end) else { return }
            lastMeasurement = measurement
            let summary = measurement.computed.summary
            if !summary.usable {
                set(.problem(summary.problems), duration: 0)
                return
            }
            if !afterMeasurement() { return }
            try await wait(.returning, runningMode == .validation && target != nil
                           ? CalibrationPlan.returningWithResult : CalibrationPlan.returning)
        }
        finish()
    }

    /// Completes a series if it is, and decides what follows. Returns whether the run goes on.
    @discardableResult
    private func afterMeasurement() -> Bool {
        guard var campaign, let step else { return false }
        if campaign.isComplete(series: step.series),
           let index = campaign.series.firstIndex(where: { $0.number == step.series }) {
            campaign.series[index].revision += 1
            campaign.series[index].completed = .now
            self.campaign = campaign
            persist()
            do {
                try store.writeManifest(series: step.series, of: campaign)
            } catch {
                storeError = error.localizedDescription
            }
            sounds.play(.seriesDone)
            log.append(.motion, "Calibration: series \(step.series) complete",
                       details: ["\(campaign.retained(series: step.series).count) measurements, manifest revision \(campaign.series[index].revision)"])
            if campaign.nextStep == nil {
                finish()
            } else {
                set(.seriesSummary(step.series), duration: 0)
            }
            return false
        }
        if case .problem = phase {
            run()
            return false
        }
        return true
    }

    private func finish() {
        guard var campaign else { return }
        campaign.finished = .now
        self.campaign = campaign
        persist()
        set(.finished, duration: 0)
        log.append(.motion, "Calibration campaign complete", details: [campaign.folder])
        deactivate()
        refresh()
    }

    // MARK: Dial

    /// Waits at least `minimum` seconds and until the remote is still, then makes its position 0° and uses
    /// the gyroscope offset measured meanwhile.
    private func settle(minimum: Double) async throws {
        set(.settling, duration: 0)
        dialAngle = nil
        angleAtStop = nil
        let began = ContinuousClock.now
        while true {
            try await Task.sleep(for: .milliseconds(100))
            if !readingsFlow {
                try await waitForReadings()
                set(.settling, duration: 0)
                continue
            }
            let now = sessionTime(.now)
            guard Self.seconds(.now - began) >= minimum, stillness.isStill(at: now),
                  let offset = stillness.meanVertical(at: now) else { continue }
            dialTracker.setOffset(offset)
            dialTracker.reset()
            zeroOffset = offset
            zeroTime = now
            dialAngle = 0
            return
        }
    }

    private func updateDial(_ sensor: MotionRecording.Sensor, _ sample: XRCMotionSample) {
        let time = sessionTime(sample.receivedAt)
        switch sensor {
        case .accelerometer:
            dialTracker.acceleration(sample.value)
        case .gyroscope:
            lastGyroscope = sample.receivedAt
            let up = dialTracker.up
            let vertical = sample.value.x * up.x + sample.value.y * up.y + sample.value.z * up.z
            stillness.settings = guidanceSettings
            stillness.add(sample.value, vertical: vertical, at: time)
            dialTracker.rotationRate(sample.value, at: time)
            guard zeroTime != nil, phase != .settling else { return }
            let angle = dialTracker.angle
            dialAngle = angle
            if let recordingStart, recording != nil {
                let t = Self.seconds(sample.receivedAt - recordingStart)
                dialPoints.append(.init(t: t, angle: angle))
                if runningMode == .guided, phase == .gesture, guide?.update(angle) == true {
                    sounds.play(.target)
                    reached.append(t)
                }
            }
        }
    }

    private func sessionTime(_ instant: ContinuousClock.Instant) -> Double {
        Self.seconds(instant - clockStart)
    }

    private func guidanceRecord() -> CalibrationGuidance? {
        guard let zeroTime, let recordingStart else { return nil }
        return CalibrationGuidance(mode: runningMode, settings: guidanceSettings, offset: zeroOffset,
                                   zeroedBefore: sessionTime(recordingStart) - zeroTime, dial: dialPoints,
                                   reached: reached, angleAtStop: angleAtStop,
                                   interruptions: dialTracker.interruptions,
                                   angleShown: runningMode == .guided)
    }

    private func waitForReadings() async throws {
        while !readingsFlow {
            if phase != .waitingForReadings { set(.waitingForReadings, duration: 0) }
            if streamTasks.isEmpty || streamTasks.contains(where: { $0.isCancelled }) { startStreams() }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private var readingsFlow: Bool {
        guard remote.connectionState == .connected, let lastGyroscope else { return false }
        return ContinuousClock.now - lastGyroscope < .seconds(1)
    }

    private func wait(_ phase: Phase, _ seconds: Double) async throws {
        set(phase, duration: seconds)
        try await Task.sleep(for: .seconds(seconds))
    }

    private func set(_ phase: Phase, duration: Double) {
        self.phase = phase
        phaseStart = .now
        phaseDuration = duration
        phaseObserver?(phase, target)
    }

    // MARK: Recording

    private func startRecording() {
        dialPoints = []
        reached = []
        notes = []
        recordedCount = 0
        recordingStart = .now
        recordingDate = .now
        recordingMonotonic = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1e9
        recording = []
    }

    private func elapsed() -> Double {
        recordingStart.map { Self.seconds(.now - $0) } ?? 0
    }

    private func checkConnection() {
        if remote.connectionState != .connected { notes.append("remote not connected at the end of the measurement") }
    }

    private func discardRecording() {
        recording = nil
        recordingStart = nil
        guide = nil
    }

    private func finishRecording(step: CalibrationPlan.Step, start: Double, end: Double) -> CalibrationMeasurement? {
        guard var campaign, let raw = recording else { return nil }
        let signals = CalibrationMeasurement.Signals(start: start, end: end, recordingEnd: elapsed())
        let guidance = guidanceRecord()
        discardRecording()
        let attempt = campaign.entries.count { $0.series == step.series && $0.index == step.index } + 1
        let computed = CalibrationComputed.compute(raw: raw, step: step, signals: signals, settings: campaign.settings,
                                                   notes: notes)
        let measurement = CalibrationMeasurement(id: UUID(), campaignID: campaign.id, seriesID: campaign.seriesID(step.series),
                                                 kind: kind, attempt: attempt, replaces: replacing, step: step,
                                                 date: recordingDate, monotonicStart: recordingMonotonic, signals: signals,
                                                 versions: .current(firmware: remote.device?.firmwareVersion),
                                                 settings: campaign.settings, notes: notes, raw: raw, computed: computed,
                                                 mode: campaign.mode, guidance: guidance)
        do {
            let entry = try store.save(measurement, in: campaign)
            if let replacing, let index = campaign.entries.firstIndex(where: { $0.id == replacing }) {
                campaign.entries[index].replacedBy = measurement.id
            }
            replacing = nil
            campaign.entries.append(entry)
            campaign.updated = .now
            self.campaign = campaign
            persist()
            log.append(.motion, "Calibration: measurement \(step.series).\(step.index) saved",
                       details: ["\(raw.count) readings", computed.summary.usable ? "usable" : "problem: \(computed.summary.problems.joined(separator: "; "))"])
            return measurement
        } catch {
            storeError = error.localizedDescription
            set(.problem(["couldn't save: \(error.localizedDescription)"]), duration: 0)
            return nil
        }
    }

    /// The retained measurements of a series, read back from their files.
    func measurements(series number: Int) -> [CalibrationMeasurement] {
        guard let campaign else { return [] }
        return campaign.retained(series: number).sorted { $0.index < $1.index }
            .compactMap { try? store.measurement($0, in: campaign) }
    }

    private var lastRetainedEntry: CalibrationCampaign.Entry? {
        campaign?.entries.last { $0.retained }
    }

    private func persist() {
        guard let campaign else { return }
        do {
            try store.save(campaign)
            storeError = nil
        } catch {
            storeError = error.localizedDescription
        }
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
#endif
