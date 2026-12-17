#if DEBUG
import CryptoKit
import Foundation
import XRCKit

/// Where calibration data comes from. Each kind has its own folder: a real remote's measurements never mix
/// with a virtual remote's or with synthetic test data.
enum CalibrationKind: String, Codable, Sendable {
    case physical, virtual, synthetic
}

/// Versions of what produced a measurement.
struct CalibrationVersions: Codable, Equatable, Sendable {
    /// XRCKit has no version constant: the version under development, from a local package.
    static let xrcKit = "0.3.0-dev (local package, uncommitted changes)"

    var firmware: String?
    var xrcKit: String = Self.xrcKit
    var xrcDemo: String
    var iOS: String
    var deviceModel: String

    static func current(firmware: String?) -> CalibrationVersions {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return CalibrationVersions(firmware: firmware, xrcDemo: "\(version) (\(build)) Debug",
                                   iOS: ProcessInfo.processInfo.operatingSystemVersionString, deviceModel: model)
    }
}

/// Every setting the computed data depends on.
struct CalibrationSettings: Codable, Equatable, Sendable {
    var detector = RotationGestureDetector.Settings()
    var tracker = RelativeOrientationTracker.Settings()
    var stillRate = VerticalRateEstimator.stillRate
    var stillTime = VerticalRateEstimator.stillTime
}

/// One measurement: what was asked, the raw readings exactly as received, and what the app computed from
/// them. Written once, never modified; a repeat is a new measurement that replaces it.
struct CalibrationMeasurement: Codable, Identifiable, Sendable {
    static let currentFormat = 1

    /// A reading as received. `t`: seconds from the start of the recording, from the reading's reception time
    /// on the iPhone (monotonic clock; the remote doesn't timestamp its readings). `chip`: the values the
    /// remote sent, in its sensor's axes; `remote`: the same in the remote's axes, as XRCKit gives them.
    /// In processing order.
    struct RawSample: Codable, Equatable, Sendable {
        var sensor: MotionRecording.Sensor
        var t: Double
        var chip: [Double]
        var remote: [Double]

        var value: XRCMotionVector { XRCMotionVector(x: remote[0], y: remote[1], z: remote[2]) }
    }

    /// When the iPhone gave its signals, seconds from the start of the recording.
    struct Signals: Codable, Equatable, Sendable {
        var start: Double
        var end: Double
        var recordingEnd: Double
    }

    var format = Self.currentFormat
    var id: UUID
    var campaignID: UUID
    var seriesID: UUID
    var kind: CalibrationKind
    var attempt: Int
    /// The measurement this one repeats, if any.
    var replaces: UUID?
    var step: CalibrationPlan.Step
    /// Start of the recording: wall clock, and seconds of the iPhone's monotonic clock.
    var date: Date
    var monotonicStart: Double
    var signals: Signals
    var versions: CalibrationVersions
    var settings: CalibrationSettings
    var notes: [String] = []
    var raw: [RawSample]
    var computed: CalibrationComputed
    /// How the angle was shown; nil for measurements made before the dial existed (turned without guidance).
    var mode: CalibrationMode?
    /// What the live dial did; nil before the dial existed and for synthetic data.
    var guidance: CalibrationGuidance?

    var fileName: String {
        String(format: "m%02d-a%d-%@.json", step.index, attempt, id.uuidString.prefix(8).lowercased())
    }
}

/// What the app computed from a measurement's raw readings with its settings. Recomputable from `raw`.
struct CalibrationComputed: Codable, Equatable, Sendable {
    /// Per gyroscope reading: vertical speed (detector's estimate, offset removed), the offset learned by
    /// the orientation tracker, and its relative orientation; all positive clockwise seen from above.
    struct Point: Codable, Equatable, Sendable {
        var t: Double
        var verticalRate: Double
        var bias: Double
        var orientation: Double
    }

    /// A detector output, replayed from the raw readings.
    struct Output: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case began, recognized, rejected }
        var kind: Kind
        var direction: RotationGestureDetector.Direction
        var start: Double
        var end: Double?
        var angle: Double?
        var peakRate: Double?
        var flatness: Double?
        var size: String?
        var reason: String?
    }

    struct Intervals: Codable, Equatable, Sendable {
        var mean: Double
        var median: Double
        var p95: Double
        var max: Double
    }

    struct Summary: Codable, Equatable, Sendable {
        var accelerometerCount: Int
        var gyroscopeCount: Int
        /// Readings per second over the recording.
        var accelerometerRate: Double?
        var gyroscopeRate: Double?
        var accelerometerIntervals: Intervals?
        var gyroscopeIntervals: Intervals?
        /// Gyroscope gaps longer than the tracker's maximum gap.
        var interruptions: Int
        /// Orientation change from the start signal to the end of the recording, degrees, positive clockwise.
        var angle: Double
        /// Vertical speed above the detector's end speed: first and last time, from the start signal.
        var motionStart: Double?
        var motionEnd: Double?
        var peakRate: Double
        /// Mean absolute vertical speed between motionStart and motionEnd.
        var meanRate: Double?
        /// Orientation change per second while held still before the signal.
        var restDrift: Double?
        var recognized: Int
        var problems: [String]
        var usable: Bool

        var estimatedDuration: Double? {
            guard let motionStart, let motionEnd else { return nil }
            return motionEnd - motionStart
        }
    }

    var points: [Point]
    var outputs: [Output]
    var summary: Summary

    /// Replays the raw readings, in their order, through the estimator, detector and tracker.
    static func compute(raw: [CalibrationMeasurement.RawSample], step: CalibrationPlan.Step,
                        signals: CalibrationMeasurement.Signals, settings: CalibrationSettings,
                        notes: [String]) -> CalibrationComputed {
        var detector = RotationGestureDetector(settings: settings.detector)
        var tracker = RelativeOrientationTracker(settings: settings.tracker)
        var points: [Point] = []
        var outputs: [Output] = []
        for sample in raw {
            switch sample.sensor {
            case .accelerometer:
                detector.acceleration(sample.value, at: sample.t)
                tracker.acceleration(sample.value)
            case .gyroscope:
                tracker.rotationRate(sample.value, at: sample.t)
                outputs += detector.rotationRate(sample.value, at: sample.t).map(Output.init)
                points.append(Point(t: sample.t, verticalRate: -detector.verticalRate, bias: tracker.bias,
                                    orientation: tracker.angle))
            }
        }
        return CalibrationComputed(points: points, outputs: outputs,
                                   summary: summarize(raw: raw, points: points, outputs: outputs, step: step,
                                                      signals: signals, settings: settings, notes: notes))
    }

    private static func summarize(raw: [CalibrationMeasurement.RawSample], points: [Point], outputs: [Output],
                                  step: CalibrationPlan.Step, signals: CalibrationMeasurement.Signals,
                                  settings: CalibrationSettings, notes: [String]) -> Summary {
        let accelerometer = raw.filter { $0.sensor == .accelerometer }.map(\.t)
        let gyroscope = points.map(\.t)
        func rate(_ times: [Double]) -> Double? {
            guard times.count > 1, let first = times.first, let last = times.last, last > first else { return nil }
            return Double(times.count - 1) / (last - first)
        }
        let gaps = zip(gyroscope, gyroscope.dropFirst()).map { $1 - $0 }
        let interruptions = gaps.count { $0 > settings.tracker.maximumGap }
        func orientation(at time: Double) -> Double {
            points.last { $0.t <= time }?.orientation ?? 0
        }
        let angle = (points.last?.orientation ?? 0) - orientation(at: signals.start)
        let moving = points.filter { $0.t >= signals.start && abs($0.verticalRate) >= settings.detector.endRate }
        let motionStart = moving.first.map { $0.t - signals.start }
        let motionEnd = moving.last.map { $0.t - signals.start }
        let span = moving.isEmpty ? [] : points.filter { $0.t >= moving[0].t && $0.t <= moving[moving.count - 1].t }
        let meanRate: Double? = span.isEmpty ? nil : span.map { abs($0.verticalRate) }.reduce(0, +) / Double(span.count)
        let peak = points.map { abs($0.verticalRate) }.max() ?? 0
        let before = points.filter { $0.t <= signals.start }
        let restDrift: Double? = before.count > 2 && signals.start > 0.5
            ? ((before.last?.orientation ?? 0) - (before.first?.orientation ?? 0)) / ((before.last?.t ?? 0) - (before.first?.t ?? 0))
            : nil

        var problems: [String] = notes
        var usable = notes.isEmpty
        let gyroRate = rate(gyroscope)
        if gyroscope.isEmpty {
            problems.append("no gyroscope readings")
            usable = false
        }
        if accelerometer.isEmpty {
            problems.append("no accelerometer readings")
            usable = false
        }
        if let gyroRate, gyroRate < 8 {
            problems.append(String(format: "gyroscope readings too sparse: %.1f per second", gyroRate))
            usable = false
        }
        if let largest = gaps.max(), largest > 1 {
            problems.append(String(format: "readings stopped for %.1f s", largest))
            usable = false
        } else if interruptions > 0 {
            problems.append("\(interruptions) interruption(s) longer than \(Int(settings.tracker.maximumGap * 1000)) ms")
        }
        if let last = gyroscope.last, last < signals.recordingEnd - 0.5 {
            problems.append(String(format: "readings ended %.1f s before the recording", signals.recordingEnd - last))
            usable = false
        }
        let beforePeak = before.map { abs($0.verticalRate) }.max() ?? 0
        if beforePeak > 30 {
            problems.append(String(format: "moved before the start signal (%.0f °/s)", beforePeak))
        }
        if step.gesture == .rotation, !gyroscope.isEmpty, peak < 20 {
            problems.append(String(format: "no turn in the readings (peak %.0f °/s): was the gesture made?", peak))
            usable = false
        }
        return Summary(accelerometerCount: accelerometer.count, gyroscopeCount: gyroscope.count,
                       accelerometerRate: rate(accelerometer), gyroscopeRate: gyroRate,
                       accelerometerIntervals: intervals(accelerometer), gyroscopeIntervals: intervals(gyroscope),
                       interruptions: interruptions, angle: angle, motionStart: motionStart, motionEnd: motionEnd,
                       peakRate: peak, meanRate: meanRate, restDrift: restDrift,
                       recognized: outputs.count { $0.kind == .recognized }, problems: problems, usable: usable)
    }

    static func intervals(_ times: [Double]) -> Intervals? {
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }.sorted()
        guard !gaps.isEmpty else { return nil }
        func quantile(_ q: Double) -> Double { gaps[min(gaps.count - 1, Int((Double(gaps.count - 1) * q).rounded()))] }
        return Intervals(mean: gaps.reduce(0, +) / Double(gaps.count), median: quantile(0.5), p95: quantile(0.95),
                         max: gaps.last ?? 0)
    }
}

extension CalibrationComputed.Output {
    init(_ output: RotationGestureDetector.Output) {
        switch output {
        case .began(let direction, let time):
            self.init(kind: .began, direction: direction, start: time)
        case .recognized(let event):
            self.init(kind: .recognized, direction: event.direction, start: event.start, end: event.end,
                      angle: event.angle, peakRate: event.peakRate, flatness: event.flatness,
                      size: event.size.rawValue)
        case .rejected(let rejection):
            self.init(kind: .rejected, direction: rejection.direction, start: rejection.start, end: rejection.end,
                      angle: rejection.angle, reason: rejection.reason.rawValue)
        }
    }
}

/// A campaign's state, rewritten after every measurement: what lets an interrupted campaign resume.
struct CalibrationCampaign: Codable, Identifiable, Equatable, Sendable {
    static let currentFormat = 1

    /// Every attempt, in order. A repeat keeps the replaced attempt, with `retained` false.
    struct Entry: Codable, Equatable, Sendable {
        var id: UUID
        var series: Int
        var index: Int
        var attempt: Int
        var file: String
        var sha256: String
        var size: Int
        var retained: Bool
        var replacedBy: UUID?
        var usable: Bool
        var date: Date
    }

    struct SeriesState: Codable, Equatable, Sendable {
        var number: Int
        var id: UUID
        /// Increases each time the series' manifest is written again (after a repeat).
        var revision: Int
        var completed: Date?
    }

    var format = Self.currentFormat
    var id: UUID
    var kind: CalibrationKind
    var planVersion = CalibrationPlan.version
    var created: Date
    var updated: Date
    var finished: Date?
    var folder: String
    var versions: CalibrationVersions
    var settings: CalibrationSettings
    var series: [SeriesState]
    var entries: [Entry] = []
    /// nil for campaigns started before the dial existed: their measurements were turned without guidance.
    var mode: CalibrationMode?

    init(kind: CalibrationKind, versions: CalibrationVersions, settings: CalibrationSettings,
         mode: CalibrationMode? = nil, date: Date = .now) {
        id = UUID()
        self.kind = kind
        self.mode = mode
        created = date
        updated = date
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: date)
        folder = "\(stamp)_\(id.uuidString.prefix(8).lowercased())"
        self.versions = versions
        self.settings = settings
        series = CalibrationPlan.series.map { SeriesState(number: $0.number, id: UUID(), revision: 0) }
    }

    /// The first step of the plan without a retained measurement.
    var nextStep: CalibrationPlan.Step? {
        CalibrationPlan.steps.first { step in
            !entries.contains { $0.retained && $0.series == step.series && $0.index == step.index }
        }
    }

    var retainedCount: Int { entries.count { $0.retained } }

    func retained(series number: Int) -> [Entry] {
        entries.filter { $0.retained && $0.series == number }
    }

    func isComplete(series number: Int) -> Bool {
        let expected = CalibrationPlan.series.first { $0.number == number }?.steps.count ?? 0
        return retained(series: number).count == expected
    }

    func seriesID(_ number: Int) -> UUID {
        series.first { $0.number == number }?.id ?? id
    }
}

/// Written when a series is complete, after its measurements: the Mac fetches a series only once its
/// manifest exists, and checks every file against it.
struct CalibrationManifest: Codable, Equatable, Sendable {
    var format = 1
    var campaignID: UUID
    var campaignFolder: String
    var kind: CalibrationKind
    var series: Int
    var seriesID: UUID
    var revision: Int
    var completed: Date
    var expected: Int
    var entries: [CalibrationCampaign.Entry]
}

/// Files in Application Support/RotationCalibration/<kind>/<campaign>/: `campaign.json`, and per series
/// `series-NN/` with its measurements and `manifest.json`. Every file is written atomically.
struct CalibrationStore: Sendable {
    let root: URL

    init(root: URL = URL.applicationSupportDirectory.appending(path: "RotationCalibration")) {
        self.root = root
    }

    func folder(_ campaign: CalibrationCampaign) -> URL {
        root.appending(path: campaign.kind.rawValue).appending(path: campaign.folder)
    }

    func seriesFolder(_ campaign: CalibrationCampaign, _ series: Int) -> URL {
        folder(campaign).appending(path: String(format: "series-%02d", series))
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func save(_ campaign: CalibrationCampaign) throws {
        let url = folder(campaign).appending(path: "campaign.json")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.encoder().encode(campaign).write(to: url, options: .atomic)
    }

    /// Writes a measurement and returns its entry for the campaign.
    func save(_ measurement: CalibrationMeasurement, in campaign: CalibrationCampaign) throws -> CalibrationCampaign.Entry {
        let folder = seriesFolder(campaign, measurement.step.series)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try Self.encoder().encode(measurement)
        try data.write(to: folder.appending(path: measurement.fileName), options: .atomic)
        return CalibrationCampaign.Entry(id: measurement.id, series: measurement.step.series, index: measurement.step.index,
                                         attempt: measurement.attempt, file: measurement.fileName,
                                         sha256: Self.sha256(data), size: data.count, retained: true, replacedBy: nil,
                                         usable: measurement.computed.summary.usable, date: measurement.date)
    }

    func writeManifest(series number: Int, of campaign: CalibrationCampaign, date: Date = .now) throws {
        guard let state = campaign.series.first(where: { $0.number == number }) else { return }
        let manifest = CalibrationManifest(campaignID: campaign.id, campaignFolder: campaign.folder, kind: campaign.kind,
                                           series: number, seriesID: state.id, revision: state.revision,
                                           completed: state.completed ?? date,
                                           expected: CalibrationPlan.series.first { $0.number == number }?.steps.count ?? 0,
                                           entries: campaign.entries.filter { $0.series == number })
        let folder = seriesFolder(campaign, number)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.encoder().encode(manifest).write(to: folder.appending(path: "manifest.json"), options: .atomic)
    }

    func measurement(_ entry: CalibrationCampaign.Entry, in campaign: CalibrationCampaign) throws -> CalibrationMeasurement {
        let data = try Data(contentsOf: seriesFolder(campaign, entry.series).appending(path: entry.file))
        return try Self.decoder().decode(CalibrationMeasurement.self, from: data)
    }

    func campaigns(_ kind: CalibrationKind) -> [CalibrationCampaign] {
        let folder = root.appending(path: kind.rawValue)
        // URL-based: the container's path holds a space ("Application Support").
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { campaignFolder in
            guard let data = try? Data(contentsOf: campaignFolder.appending(path: "campaign.json")) else {
                return nil
            }
            return try? Self.decoder().decode(CalibrationCampaign.self, from: data)
        }
        .sorted { $0.created > $1.created }
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
