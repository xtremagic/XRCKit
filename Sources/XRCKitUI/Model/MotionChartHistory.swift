#if os(iOS)
import Foundation
import Observation
import XRCKit

/// The readings the Motion charts draw, published at most ``interval`` apart.
///
/// Every reading is kept (``MotionMonitor/capacity`` per sensor, as before), whatever the publication rate: only
/// what the charts observe, ``accelerometer`` and ``gyroscope``, changes at most 10 times per second. A reading
/// that arrives ``interval`` or more after the last publication is published at once; one that arrives sooner
/// is published by a single pending publication at the end of the interval, with every reading received
/// meanwhile. Nothing waits while no reading arrives, and nothing is queued.
@MainActor
@Observable
final class MotionChartHistory {
    enum Sensor: Hashable, CaseIterable { case accelerometer, gyroscope }

    /// What a chart draws: the readings of the last ``MotionMonitor/window`` seconds, and the start of the
    /// time axis (the last reading's time minus the window, at least 0).
    struct Frame: Equatable {
        var points: [MotionMonitor.Point]
        var start: Double
    }

    /// The shortest time between two publications.
    static let interval: Duration = .milliseconds(100)

    /// Observed by the accelerometer chart only.
    private(set) var accelerometer = Frame(points: [], start: 0)
    /// Observed by the gyroscope chart only.
    private(set) var gyroscope = Frame(points: [], start: 0)

    @ObservationIgnored private var accelerometerPoints: [MotionMonitor.Point] = []
    @ObservationIgnored private var gyroscopePoints: [MotionMonitor.Point] = []
    /// The sensors with readings not yet published.
    @ObservationIgnored private var unpublished: Set<Sensor> = []
    @ObservationIgnored private var lastPublication: ContinuousClock.Instant?
    /// The one pending publication, if any.
    @ObservationIgnored private var pendingPublication: Task<Void, Never>?
    @ObservationIgnored private let clock: any EventClock

    /// Publications so far (leading and trailing; not ``clear(_:)``): for tests and measurements.
    @ObservationIgnored private(set) var publicationCount = 0
    /// Whether a publication waits for the end of the interval.
    var hasPendingPublication: Bool { pendingPublication != nil }
    /// The pending publication, so that tests can wait for it once their clock has woken it.
    var pendingPublicationTask: Task<Void, Never>? { pendingPublication }

    /// `clock` times the publications; tests pass a virtual clock.
    init(clock: any EventClock = SystemEventClock()) {
        self.clock = clock
    }

    deinit {
        pendingPublication?.cancel()
    }

    /// The frame a sensor's chart draws. Reading it observes that sensor's frame only.
    func frame(_ sensor: Sensor) -> Frame {
        switch sensor {
        case .accelerometer: accelerometer
        case .gyroscope: gyroscope
        }
    }

    /// Every reading kept for `sensor`, oldest first, unthrottled.
    func points(_ sensor: Sensor) -> [MotionMonitor.Point] {
        switch sensor {
        case .accelerometer: accelerometerPoints
        case .gyroscope: gyroscopePoints
        }
    }

    /// Keeps `point` (the oldest goes beyond ``MotionMonitor/capacity``) and publishes it now or at the end of
    /// the interval.
    func append(_ point: MotionMonitor.Point, to sensor: Sensor) {
        switch sensor {
        case .accelerometer: Self.append(point, to: &accelerometerPoints)
        case .gyroscope: Self.append(point, to: &gyroscopePoints)
        }
        unpublished.insert(sensor)
        guard pendingPublication == nil else { return }  // the pending publication will include it
        let now = clock.now
        if let lastPublication, now - lastPublication < Self.interval {
            schedulePublication(at: lastPublication + Self.interval)
        } else {
            publish()
        }
    }

    /// Empties the sensor's history and its chart at once: its stream starts or ends.
    func clear(_ sensor: Sensor) {
        unpublished.remove(sensor)
        switch sensor {
        case .accelerometer:
            accelerometerPoints = []
            if accelerometer != Frame(points: [], start: 0) { accelerometer = Frame(points: [], start: 0) }
        case .gyroscope:
            gyroscopePoints = []
            if gyroscope != Frame(points: [], start: 0) { gyroscope = Frame(points: [], start: 0) }
        }
    }

    /// Motion stops (tab hidden, dashboard closed): the pending publication is cancelled. The readings stay.
    func suspend() {
        pendingPublication?.cancel()
        pendingPublication = nil
        lastPublication = nil
    }

    // MARK: Publication

    private func schedulePublication(at deadline: ContinuousClock.Instant) {
        pendingPublication = Task { [weak self, clock] in
            do { try await clock.sleep(until: deadline) } catch { return }
            // Cancelled after the clock woke it: `suspend()` already forgot it.
            guard !Task.isCancelled, let self else { return }
            pendingPublication = nil
            publish()
        }
    }

    private func publish() {
        lastPublication = clock.now
        publicationCount += 1
        for sensor in unpublished {
            switch sensor {
            case .accelerometer: accelerometer = Self.frame(of: accelerometerPoints)
            case .gyroscope: gyroscope = Self.frame(of: gyroscopePoints)
            }
        }
        unpublished = []
    }

    private static func append(_ point: MotionMonitor.Point, to points: inout [MotionMonitor.Point]) {
        points.append(point)
        let excess = points.count - MotionMonitor.capacity
        if excess > 0 { points.removeFirst(excess) }
    }

    /// The window ending at the sensor's last reading: one copy of the visible readings.
    private static func frame(of points: [MotionMonitor.Point]) -> Frame {
        let start = max(0, (points.last?.time ?? 0) - MotionMonitor.window)
        return Frame(points: points.filter { $0.time >= start }, start: start)
    }
}
#endif
