import CryptoKit
import Foundation
import Testing
import XRCKit
@testable import XRCDemo

/// The guided calibration's plan, files and synthetic series: what the Mac's fetch relies on.
struct CalibrationTests {
    /// With a space in its path, like the app's container.
    static func temporaryStore() -> CalibrationStore {
        CalibrationStore(root: FileManager.default.temporaryDirectory.appending(path: "Application Support \(UUID().uuidString)"))
    }

    @Test func thePlanHas53MeasurementsIn9Series() {
        #expect(CalibrationPlan.series.count == 9)
        #expect(CalibrationPlan.steps.count == 53)
        #expect(CalibrationPlan.series.map(\.steps.count) == [5, 5, 5, 5, 5, 5, 10, 10, 3])
        let rotations = CalibrationPlan.series.prefix(6)
        #expect(rotations.map { $0.steps[0].angle } == [30, 30, 90, 90, 180, 180])
        #expect(rotations.map { $0.steps[0].direction } == [.clockwise, .counterclockwise, .clockwise, .counterclockwise,
                                                            .clockwise, .counterclockwise])
        for series in rotations {
            #expect(series.steps.map(\.speed) == CalibrationPlan.rotationSpeeds)
        }
        #expect(CalibrationPlan.series[6].steps.map(\.side) == Array(repeating: ["left", "right"], count: 5).flatMap { $0 })
        #expect(CalibrationPlan.series[8].steps.allSatisfy { $0.gestureWindow == 10 })
        // Every step is numbered in order within its series.
        for series in CalibrationPlan.series {
            #expect(series.steps.map(\.index) == Array(1...series.steps.count))
            #expect(series.steps.allSatisfy { $0.series == series.number })
        }
    }

    @Test func syntheticSeriesAreWrittenWithAVerifiableManifest() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        #expect(try CalibrationSynthetic.addSeries(count: 1, store: store) == [1])
        let campaign = try #require(store.campaigns(.synthetic).first)
        #expect(campaign.kind == .synthetic)
        #expect(campaign.retainedCount == 5)
        #expect(campaign.nextStep?.series == 2 && campaign.nextStep?.index == 1)
        let folder = store.seriesFolder(campaign, 1)
        let manifest = try CalibrationStore.decoder().decode(CalibrationManifest.self,
                                                              from: Data(contentsOf: folder.appending(path: "manifest.json")))
        #expect(manifest.revision == 1 && manifest.expected == 5 && manifest.entries.count == 5)
        for entry in manifest.entries {
            let data = try Data(contentsOf: folder.appending(path: entry.file))
            #expect(data.count == entry.size)
            #expect(CalibrationStore.sha256(data) == entry.sha256)
            let measurement = try CalibrationStore.decoder().decode(CalibrationMeasurement.self, from: data)
            #expect(measurement.kind == .synthetic && measurement.id == entry.id)
            #expect(measurement.notes.contains { $0.hasPrefix("synthetic") })
        }
        // A second call adds the next series to the same campaign.
        #expect(try CalibrationSynthetic.addSeries(count: 2, store: store) == [2, 3])
        #expect(store.campaigns(.synthetic).count == 1)
        #expect(store.campaigns(.physical).isEmpty)
    }

    @Test func aSynthetic90DegreeClockwiseTurnIsRecognized() throws {
        let step = try #require(CalibrationPlan.series[2].steps.first { $0.speed == .natural })
        let (raw, signals) = CalibrationSynthetic.readings(for: step)
        let computed = CalibrationComputed.compute(raw: raw, step: step, signals: signals, settings: CalibrationSettings(),
                                                   notes: [])
        let events = computed.outputs.filter { $0.kind == .recognized }
        #expect(events.count == 1)
        #expect(events.first?.direction == .clockwise)
        #expect(abs(computed.summary.angle - 90) < 15)
        #expect(computed.summary.usable)
        #expect((computed.summary.gyroscopeRate ?? 0) > 15)
        #expect(computed.points.count == raw.count { $0.sensor == .gyroscope })
    }

    @Test func syntheticStillAndLateralMakeNoEvent() {
        for series in [6, 8] {
            let step = CalibrationPlan.series[series].steps[0]
            let (raw, signals) = CalibrationSynthetic.readings(for: step)
            let computed = CalibrationComputed.compute(raw: raw, step: step, signals: signals,
                                                       settings: CalibrationSettings(), notes: [])
            #expect(computed.outputs.allSatisfy { $0.kind != .recognized }, "series \(series + 1)")
        }
    }

    @Test func missingReadingsMakeAnUnusableMeasurement() {
        let step = CalibrationPlan.series[2].steps[0]
        let signals = CalibrationMeasurement.Signals(start: 1.5, end: 5.5, recordingEnd: 7)
        let empty = CalibrationComputed.compute(raw: [], step: step, signals: signals, settings: CalibrationSettings(),
                                                notes: [])
        #expect(!empty.summary.usable)
        #expect(empty.summary.problems.contains("no gyroscope readings"))
        // Readings that stop half way.
        let (raw, full) = CalibrationSynthetic.readings(for: step)
        let cut = raw.filter { $0.t < 3 }
        let stopped = CalibrationComputed.compute(raw: cut, step: step, signals: full, settings: CalibrationSettings(),
                                                  notes: [])
        #expect(!stopped.summary.usable)
        // A rotation asked but not made.
        let still = CalibrationSynthetic.readings(for: CalibrationPlan.series[8].steps[0]).0
        let notMade = CalibrationComputed.compute(raw: still, step: step, signals: full, settings: CalibrationSettings(),
                                                  notes: [])
        #expect(!notMade.summary.usable)
    }

    @Test func aReplacedMeasurementMakesItsStepNextAgain() throws {
        var campaign = CalibrationCampaign(kind: .virtual, versions: CalibrationSynthetic.versions,
                                           settings: CalibrationSettings())
        let first = try #require(campaign.nextStep)
        campaign.entries.append(.init(id: UUID(), series: first.series, index: first.index, attempt: 1, file: "a.json",
                                      sha256: "", size: 0, retained: true, replacedBy: nil, usable: true, date: .now))
        #expect(campaign.nextStep?.index == 2)
        campaign.entries[0].retained = false
        #expect(campaign.nextStep == first)
        #expect(!campaign.isComplete(series: 1))
    }

    @Test func campaignsRoundTripAndKindsStayApart() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let campaign = CalibrationCampaign(kind: .physical, versions: CalibrationSynthetic.versions,
                                           settings: CalibrationSettings())
        try store.save(campaign)
        // Dates are kept to the second (ISO 8601); the monotonic times carry the precision.
        #expect(store.campaigns(.physical).map(\.id) == [campaign.id])
        #expect(store.campaigns(.physical).first?.folder == campaign.folder)
        #expect(store.campaigns(.virtual).isEmpty)
        #expect(store.folder(campaign).path().contains("/physical/"))
        #expect(campaign.folder.hasSuffix(campaign.id.uuidString.prefix(8).lowercased()))
    }

    @MainActor @Test func theBeepsAreValidWaveFiles() {
        let data = CalibrationSounds.wave(CalibrationSounds.tones(.go))
        #expect(data.prefix(4) == Data("RIFF".utf8))
        #expect(data.count == 44 + Int(0.35 * 44_100) * 2)
    }

    // MARK: Guidance

    /// This remote's gyroscope reads about 8.4 °/s at rest, more than the estimator's still limit.
    static let restOffset = XRCMotionVector(x: 2.4, y: -7.7, z: -2.6)

    @Test func aStillRemoteIsStillWhateverItsOffset() {
        var stillness = StillnessDetector()
        var jitter: UInt64 = 7
        for index in 0..<30 {
            jitter = jitter &* 6364136223846793005 &+ 1442695040888963407
            let noise = Double(jitter >> 40) / Double(1 << 24) - 0.5
            let value = XRCMotionVector(x: Self.restOffset.x + noise, y: Self.restOffset.y - noise, z: Self.restOffset.z + noise / 2)
            stillness.add(value, vertical: value.z, at: Double(index) * 0.05)
        }
        #expect(stillness.isStill(at: 1.45))
        #expect(abs((stillness.meanVertical(at: 1.45) ?? 0) - Self.restOffset.z) < 0.3)
        // Not long enough yet.
        #expect(!stillness.isStill(at: 0.5))
        // Readings stopped.
        #expect(!stillness.isStill(at: 3))
    }

    @Test func aTurningRemoteIsNotStill() {
        var stillness = StillnessDetector()
        for index in 0..<30 {
            let t = Double(index) * 0.05
            let value = XRCMotionVector(x: Self.restOffset.x, y: Self.restOffset.y, z: Self.restOffset.z + 40 * sin(t * 4))
            stillness.add(value, vertical: value.z, at: t)
        }
        #expect(!stillness.isStill(at: 1.45))
    }

    @Test func theDialStaysAtZeroWithTheMeasuredOffset() {
        func run(seeded: Bool) -> Double {
            var tracker = RelativeOrientationTracker()
            tracker.acceleration(XRCMotionVector(x: 0, y: 0, z: 1))
            let up = tracker.up
            let vertical = Self.restOffset.x * up.x + Self.restOffset.y * up.y + Self.restOffset.z * up.z
            if seeded { tracker.setOffset(vertical) }
            tracker.reset()
            for index in 0...200 {
                tracker.rotationRate(Self.restOffset, at: Double(index) * 0.05)
            }
            return tracker.angle
        }
        // Ten seconds still: the unseeded tracker drifts with the offset, the seeded one doesn't.
        #expect(abs(run(seeded: false)) > 10)
        #expect(abs(run(seeded: true)) < 0.5)
    }

    @Test func theTargetZonesFollowTheRequestedDirection() {
        let settings = CalibrationGuidanceSettings()
        let clockwise = TargetGuide(target: 90, settings: settings)
        #expect(clockwise.zone(0) == .toward)
        #expect(clockwise.zone(-4) == .toward)
        #expect(clockwise.zone(-6) == .wrongWay)
        #expect(clockwise.zone(86) == .reached)
        #expect(clockwise.zone(95) == .reached)
        #expect(clockwise.zone(96) == .over)
        let counterclockwise = TargetGuide(target: -30, settings: settings)
        #expect(counterclockwise.zone(-28) == .reached)
        #expect(counterclockwise.zone(10) == .wrongWay)
        #expect(counterclockwise.zone(-40) == .over)
        #expect(counterclockwise.progress(-20) == 20)
    }

    @Test func theTargetSoundPlaysOncePerApproach() {
        var guide = TargetGuide(target: 30, settings: CalibrationGuidanceSettings())
        let path: [Double] = [0, 10, 20, 26, 28, 31, 34, 36, 33, 30, 40, 30, 20, 27]
        let sounds = path.map { guide.update($0) }
        // Enters at 26; wobbling inside or just outside (36) doesn't replay; 40 leaves by more than the
        // re-arm margin, so 30 plays again; 20 re-arms, 27 plays again.
        #expect(sounds.enumerated().filter(\.element).map(\.offset) == [3, 11, 13])
    }

    @Test func campaignsKeepTheirModeAndEarlierOnesHaveNone() throws {
        let store = Self.temporaryStore()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let guided = CalibrationCampaign(kind: .physical, versions: CalibrationSynthetic.versions,
                                         settings: CalibrationSettings(), mode: .guided)
        let earlier = CalibrationCampaign(kind: .physical, versions: CalibrationSynthetic.versions,
                                          settings: CalibrationSettings())
        try store.save(guided)
        try store.save(earlier)
        let modes = Dictionary(uniqueKeysWithValues: store.campaigns(.physical).map { ($0.id, $0.mode) })
        #expect(modes[guided.id] == .guided)
        #expect(modes[earlier.id] == .some(nil))
        // Files written before the dial have no mode key: it stays absent.
        let json = try String(contentsOf: store.folder(earlier).appending(path: "campaign.json"), encoding: .utf8)
        #expect(!json.contains("\"mode\""))
    }
}
