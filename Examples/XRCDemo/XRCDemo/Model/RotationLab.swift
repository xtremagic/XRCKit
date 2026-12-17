#if DEBUG
import Foundation
import Observation
import XRCKit

/// EXPERIMENTAL, Debug only in the app. The Rotation Lab: runs ``RelativeOrientationTracker`` (continuous
/// relative orientation) and ``RotationGestureDetector`` (one event per gesture) side by side on the remote's
/// live readings, and records labelled gestures for the measurement campaign. Uses only XRCKit's public
/// motion streams.
@MainActor
@Observable
final class RotationLab {
    struct DetectedEvent: Identifiable, Equatable {
        let id: Int
        let date: Date
        let event: RotationGestureDetector.Event
    }

    /// The relative orientation as the dial shows it. `epoch` changes when the reference does (reset,
    /// restart), so the dial can tell a jump from a turn.
    struct Orientation: Equatable {
        var epoch = 0
        /// Degrees since the reference, positive clockwise seen from above, not wrapped.
        var angle: Double = 0
        var wrapped: Double { RelativeOrientationTracker.wrapped(angle) }
    }

    struct RejectedGesture: Identifiable, Equatable {
        let id: Int
        let date: Date
        let rejection: RotationGestureDetector.Rejection
    }

    let remote: XRCRemote
    let log: EventLog

    /// Streams both sensors while true.
    var isRunning = false {
        didSet { if isRunning != oldValue { runningChanged() } }
    }
    var settings = RotationGestureDetector.Settings() {
        didSet { detector.settings = settings }
    }

    // Live state
    private(set) var verticalRate: Double = 0
    private(set) var gesture: RotationGestureDetector.Gesture?
    private(set) var lastEvent: DetectedEvent?
    private(set) var events: [DetectedEvent] = []
    private(set) var rejections: [RejectedGesture] = []
    private(set) var hasGravity = false
    private(set) var bias: Double = 0
    private(set) var orientation = Orientation()
    /// Vertical speed from the tracker, °/s, positive clockwise seen from above.
    private(set) var orientationRate: Double = 0
    private(set) var isAtRest = true
    private(set) var interruptions = 0

    // Recording
    var recordingLabel: MotionRecording.Label = .clockwise
    var recordingNote = ""
    private(set) var isRecording = false
    private(set) var recordingSamples: [MotionRecording.Sample] = []
    private(set) var recordings: [MotionRecording] = []
    private(set) var storeError: String?

    @ObservationIgnored private var detector = RotationGestureDetector()
    @ObservationIgnored private var tracker = RelativeOrientationTracker()
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private let origin = ContinuousClock.now
    @ObservationIgnored private var recordingOrigin: ContinuousClock.Instant?
    @ObservationIgnored private var recordingDate = Date.now
    @ObservationIgnored private var nextID = 0
    @ObservationIgnored private let store: MotionRecordingStore

    init(remote: XRCRemote, log: EventLog, store: MotionRecordingStore = MotionRecordingStore()) {
        self.remote = remote
        self.log = log
        self.store = store
        recordings = store.load()
    }

    deinit {
        for task in tasks { task.cancel() }
    }

    // MARK: Streams

    private func runningChanged() {
        for task in tasks { task.cancel() }
        tasks = []
        if isRecording { stopRecording(save: true) }
        gesture = nil
        verticalRate = 0
        orientationRate = 0
        log.append(.motion, isRunning ? "Rotation Lab started" : "Rotation Lab stopped",
                   details: ["Experimental: accelerometer and gyroscope"])
        guard isRunning else { return }
        detector = RotationGestureDetector(settings: settings)
        // The remote may have moved while nothing was read: start from a new reference.
        tracker = RelativeOrientationTracker()
        publishOrientation(newReference: true)
        let accelerations = remote.motion.accelerations()
        let rates = remote.motion.rotationRates()
        tasks = [
            Task { [weak self] in
                for await sample in accelerations { self?.received(.accelerometer, sample) }
            },
            Task { [weak self] in
                for await sample in rates { self?.received(.gyroscope, sample) }
            },
        ]
    }

    func received(_ sensor: MotionRecording.Sensor, _ sample: XRCMotionSample) {
        let time = seconds(sample.receivedAt - origin)
        if isRecording, let recordingOrigin {
            let value = sample.value
            recordingSamples.append(MotionRecording.Sample(sensor: sensor, time: seconds(sample.receivedAt - recordingOrigin),
                                                           x: value.x, y: value.y, z: value.z))
        }
        switch sensor {
        case .accelerometer:
            detector.acceleration(sample.value, at: time)
            tracker.acceleration(sample.value)
            hasGravity = tracker.hasGravity
        case .gyroscope:
            // The tracker first: it follows every reading, whatever the detector decides.
            tracker.rotationRate(sample.value, at: time)
            publishOrientation(newReference: false)
            let outputs = detector.rotationRate(sample.value, at: time)
            verticalRate = detector.verticalRate
            gesture = detector.gesture
            for output in outputs { handle(output) }
        }
    }

    private func handle(_ output: RotationGestureDetector.Output) {
        switch output {
        case .began:
            break
        case .recognized(let event):
            let detected = DetectedEvent(id: nextID, date: .now, event: event)
            nextID += 1
            lastEvent = detected
            events.insert(detected, at: 0)
            if events.count > 50 { events.removeLast() }
            log.append(.motion, "Rotation: \(event.size.title) \(event.direction.title.lowercased())",
                       details: [event.summary, "experimental detector"])
        case .rejected(let rejection):
            rejections.insert(RejectedGesture(id: nextID, date: .now, rejection: rejection), at: 0)
            nextID += 1
            if rejections.count > 50 { rejections.removeLast() }
        }
    }

    /// Makes the remote's current orientation the reference, 0°.
    func resetOrientation() {
        let previous = orientation.wrapped
        tracker.reset()
        publishOrientation(newReference: true)
        log.append(.motion, "Orientation reset", details: [String(format: "Was %+.0f°, now 0°", previous)])
    }

    private func publishOrientation(newReference: Bool) {
        let next = Orientation(epoch: orientation.epoch + (newReference ? 1 : 0), angle: tracker.angle)
        if next != orientation { orientation = next }
        if orientationRate != tracker.rate { orientationRate = tracker.rate }
        if isAtRest != tracker.isAtRest { isAtRest = tracker.isAtRest }
        if interruptions != tracker.interruptions { interruptions = tracker.interruptions }
        if bias != tracker.bias { bias = tracker.bias }
    }

    func clearEvents() {
        events = []
        rejections = []
        lastEvent = nil
    }

    /// Events by direction, since the last clear.
    func count(_ direction: RotationGestureDetector.Direction) -> Int {
        events.count { $0.event.direction == direction }
    }

    // MARK: Recording

    func startRecording() {
        guard !isRecording else { return }
        if !isRunning { isRunning = true }
        recordingSamples = []
        recordingOrigin = .now
        recordingDate = .now
        isRecording = true
    }

    func stopRecording(save: Bool) {
        guard isRecording else { return }
        isRecording = false
        recordingOrigin = nil
        guard save, !recordingSamples.isEmpty else {
            recordingSamples = []
            return
        }
        let recording = MotionRecording(label: recordingLabel, note: recordingNote, date: recordingDate,
                                        samples: recordingSamples)
        recordingSamples = []
        recordings.insert(recording, at: 0)
        log.append(.motion, "Recorded: \(recording.label.title)",
                   details: ["\(recording.samples.count) readings, \(String(format: "%.1f", recording.duration)) s"])
        persist()
    }

    func delete(_ recording: MotionRecording) {
        recordings.removeAll { $0.id == recording.id }
        persist()
    }

    func deleteAll() {
        recordings = []
        persist()
    }

    /// What the current settings detect in a recording.
    func analysis(of recording: MotionRecording) -> [RotationGestureDetector.Output] {
        RotationGestureDetector.replay(recording.samples, settings: settings)
    }

    private func persist() {
        do {
            try store.save(recordings)
            storeError = nil
        } catch {
            storeError = error.localizedDescription
        }
    }

    private func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}

/// What the campaign's results say about the current settings, from the recordings.
struct CampaignSummary {
    struct Row: Identifiable {
        var label: MotionRecording.Label
        var recordings: Int
        /// Recordings with exactly the expected event (one event in the right direction), or with none
        /// when none is expected.
        var correct: Int
        /// Events in the wrong direction, or events where none is expected.
        var falseEvents: Int
        /// Expected gestures with no event.
        var missed: Int
        var id: MotionRecording.Label { label }
    }

    var rows: [Row]

    init(recordings: [MotionRecording], settings: RotationGestureDetector.Settings) {
        rows = MotionRecording.Label.allCases.compactMap { label in
            let matching = recordings.filter { $0.label == label }
            guard !matching.isEmpty else { return nil }
            var row = Row(label: label, recordings: matching.count, correct: 0, falseEvents: 0, missed: 0)
            for recording in matching {
                let events = RotationGestureDetector.replay(recording.samples, settings: settings).compactMap {
                    if case .recognized(let event) = $0 { event } else { nil }
                }
                if let expected = label.expected {
                    let right = events.count { $0.direction == expected }
                    row.falseEvents += events.count - right
                    if right == 0 { row.missed += 1 }
                    if right == 1 && events.count == 1 { row.correct += 1 }
                } else {
                    row.falseEvents += events.count
                    if events.isEmpty { row.correct += 1 }
                }
            }
            return row
        }
    }
}
#endif
