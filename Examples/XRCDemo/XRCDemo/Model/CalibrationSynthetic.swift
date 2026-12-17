#if DEBUG
import Foundation
import XRCKitTesting
import XRCKit

/// EXPERIMENTAL, Debug only. Synthetic calibration series, generated on the iPhone, to test the chain that
/// fetches and analyzes campaigns without touching the remote. Written under the `synthetic` kind, never
/// with a real remote's measurements, and marked synthetic in every file (`kind`, firmware "synthetic").
///
/// Launch arguments (for example through `devicectl device process launch`):
/// `-XRCCalibrationSyntheticSeries N` adds the next N series of the synthetic campaign;
/// `-XRCCalibrationResetSynthetic YES` deletes all synthetic data first.
enum CalibrationSynthetic {
    static let seriesArgument = "XRCCalibrationSyntheticSeries"
    static let resetArgument = "XRCCalibrationResetSynthetic"

    @MainActor
    static func handleLaunchArguments(store: CalibrationStore = CalibrationStore(), log: EventLog?) {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: resetArgument) {
            try? FileManager.default.removeItem(at: store.root.appending(path: CalibrationKind.synthetic.rawValue))
            log?.append(.motion, "Synthetic calibration data deleted")
        }
        let count = defaults.integer(forKey: seriesArgument)
        guard count > 0 else { return }
        do {
            let written = try addSeries(count: count, store: store)
            log?.append(.motion, "Synthetic calibration series written", details: written.map { "series \($0)" })
        } catch {
            log?.append(.motion, "Synthetic calibration failed", details: [error.localizedDescription])
        }
    }

    /// Adds the next `count` series to the unfinished synthetic campaign (a new one if none). Returns the
    /// series numbers written.
    @discardableResult
    static func addSeries(count: Int, store: CalibrationStore, date: Date = .now) throws -> [Int] {
        var campaign = store.campaigns(.synthetic).first { $0.finished == nil }
            ?? CalibrationCampaign(kind: .synthetic, versions: versions, settings: CalibrationSettings(), date: date)
        var written: [Int] = []
        for _ in 0..<count {
            guard let first = campaign.nextStep else { break }
            let series = CalibrationPlan.series.first { $0.number == first.series }!
            for step in series.steps where !campaign.entries.contains(where: { $0.retained && $0.series == step.series && $0.index == step.index }) {
                let (raw, signals) = readings(for: step)
                let measurement = CalibrationMeasurement(
                    id: UUID(), campaignID: campaign.id, seriesID: campaign.seriesID(step.series), kind: .synthetic,
                    attempt: 1, replaces: nil, step: step, date: date, monotonicStart: 0, signals: signals,
                    versions: versions, settings: campaign.settings, notes: ["synthetic: generated, not measured"],
                    raw: raw, computed: CalibrationComputed.compute(raw: raw, step: step, signals: signals,
                                                                    settings: campaign.settings, notes: []))
                campaign.entries.append(try store.save(measurement, in: campaign))
            }
            if let index = campaign.series.firstIndex(where: { $0.number == series.number }) {
                campaign.series[index].revision += 1
                campaign.series[index].completed = date
            }
            campaign.updated = date
            if campaign.nextStep == nil { campaign.finished = date }
            try store.save(campaign)
            try store.writeManifest(series: series.number, of: campaign, date: date)
            written.append(series.number)
        }
        return written
    }

    static var versions: CalibrationVersions {
        var versions = CalibrationVersions.current(firmware: "synthetic")
        versions.xrcDemo += " (synthetic data)"
        return versions
    }

    /// Readings about 20 per second, irregular, like firmware 2.1.x: the requested gesture, in the remote's
    /// axes, deterministic for a step.
    static func readings(for step: CalibrationPlan.Step)
        -> ([CalibrationMeasurement.RawSample], CalibrationMeasurement.Signals) {
        var random = Generator(seed: UInt64(step.series * 100 + step.index))
        let start = step.holdBefore
        let end = start + step.gestureWindow
        let signals = CalibrationMeasurement.Signals(start: start, end: end, recordingEnd: end + step.holdAfter)
        // The gesture: a smooth profile starting 0.3 s after the signal.
        let begin = start + 0.3
        let duration = step.illustrationDuration
        let scale = 1 + (random.next() - 0.5) * 0.16
        var raw: [CalibrationMeasurement.RawSample] = []
        var time = 0.02
        var index = 0
        while time < signals.recordingEnd {
            let phase = (time - begin) / duration
            let inside = (0...1).contains(phase)
            let bell = inside ? sin(.pi * phase) : 0
            var gyro = (x: random.noise(0.2), y: random.noise(0.2), z: random.noise(0.2))
            var accel = (x: random.noise(0.01), y: random.noise(0.01), z: 1 + random.noise(0.01))
            switch step.gesture {
            case .rotation:
                let angle = (step.angle ?? 90) * scale * (step.direction == .clockwise ? -1 : 1)
                gyro.z += angle * .pi / (2 * duration) * bell
            case .lateral:
                accel.x += (step.side == "left" ? -1 : 1) * 0.3 * (inside ? sin(2 * .pi * phase) : 0)
                gyro.z += 8 * bell
            case .ordinary:
                let roll = 70 * bell * .pi / 180
                gyro.y += 70 * .pi / (2 * duration) * (inside ? cos(.pi * phase) : 0) * 2
                gyro.z += 12 * bell
                accel = (x: sin(roll) + accel.x, y: accel.y, z: cos(roll) + accel.z - 1)
            case .still:
                gyro.z += 0.8
            }
            raw.append(.init(sensor: .accelerometer, t: time, chip: [accel.x, accel.y, accel.z],
                             remote: [accel.x, accel.y, accel.z]))
            raw.append(.init(sensor: .gyroscope, t: time + 0.001, chip: [gyro.x, gyro.y, gyro.z],
                             remote: [gyro.x, gyro.y, gyro.z]))
            time += 0.05 + Double((index * 37) % 7 - 3) * 0.005
            index += 1
        }
        return (raw, signals)
    }

    /// A small deterministic generator: the same step always gives the same readings.
    struct Generator {
        var state: UInt64

        init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }

        /// 0..<1.
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }

        mutating func noise(_ amplitude: Double) -> Double { (next() - 0.5) * 2 * amplitude }
    }

    /// With `-XRCCalibrationVirtualTurns YES`, the virtual remote acts out each requested turn during the
    /// gesture (95 to 110 % of the angle, in 1.5 s) with the real remote's gyroscope offset at rest, so the
    /// dial can be checked in the Simulator. Virtual readings only: never physical data.
    @MainActor static func actOutTurns(_ session: CalibrationSession, with remote: XRCVirtualRemote) {
        guard UserDefaults.standard.bool(forKey: "XRCCalibrationVirtualTurns") else { return }
        let offset = XRCMotionVector(x: 2.4, y: -7.7, z: -2.6)
        let flat = XRCMotionVector(x: 0, y: 0, z: 1)
        var turn = 0
        session.phaseObserver = { [weak remote] phase, target in
            guard let remote else { return }
            switch phase {
            case .gesture:
                guard let target else { return }
                turn += 1
                let angle = target * [1.0, 1.1, 0.95][turn % 3]
                let duration = 1.5
                remote.startMotion(XRCMotionScenario(duration: nil) { time in
                    let t = Double(time.components.seconds) + Double(time.components.attoseconds) / 1e18
                    // Counterclockwise is positive around z: a clockwise target turns negatively.
                    let rate = t < duration ? -angle * .pi / (2 * duration) * sin(.pi * t / duration) : 0
                    return .init(acceleration: flat, rotationRate: XRCMotionVector(x: offset.x, y: offset.y, z: offset.z + rate))
                }.noise(acceleration: 0.004, rotationRate: 0.3))
            case .settling:
                remote.startMotion(.steady(.init(acceleration: flat, rotationRate: offset)).noise(acceleration: 0.004, rotationRate: 0.3))
            default:
                break
            }
        }
    }
}
#endif
