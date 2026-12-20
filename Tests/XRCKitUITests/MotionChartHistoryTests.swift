#if os(iOS)
import Observation
import Synchronization
import Testing
import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// The charts' history on a virtual clock: every reading kept, at most one publication per 100 ms, one pending
/// publication at most, none after `suspend()`.
@MainActor
final class MotionChartHistoryTests {
    private let clock: XRCVirtualClock
    private let origin: ContinuousClock.Instant
    private let history: MotionChartHistory
    private var nextID = 0

    init() {
        let clock = XRCVirtualClock()
        self.clock = clock
        origin = clock.now
        history = MotionChartHistory(clock: clock)
    }

    /// Lets a woken publication run on the main actor.
    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    /// Moves the clock to `milliseconds` after the origin and lets what is due run.
    private func advance(to milliseconds: Int) async {
        // A publication just scheduled may not wait on the clock yet: let it start (other suites share the main
        // actor, so a fixed number of yields isn't enough).
        while history.pendingPublicationTask != nil, clock.waitingTaskCount == 0 { await Task.yield() }
        let pending = history.pendingPublicationTask
        clock.advance(to: origin + .milliseconds(milliseconds))
        // Woken (no longer waiting on the clock): wait until it has published.
        if let pending, clock.waitingTaskCount == 0 { await pending.value }
    }

    private func point(at milliseconds: Int) -> MotionMonitor.Point {
        defer { nextID += 1 }
        let value = Double(nextID)
        return MotionMonitor.Point(id: nextID, time: Double(milliseconds) / 1000,
                                   value: XRCMotionVector(x: value, y: -value, z: value / 2))
    }

    /// Readings every `step` ms from `from` (included) to `to` (excluded), the clock following them. Returns
    /// what was appended.
    @discardableResult
    private func feed(_ sensor: MotionChartHistory.Sensor, from: Int = 0, to: Int,
                               step: Int) async -> [MotionMonitor.Point] {
        var appended: [MotionMonitor.Point] = []
        for milliseconds in stride(from: from, to: to, by: step) {
            await advance(to: milliseconds)
            let point = point(at: milliseconds)
            history.append(point, to: sensor)
            appended.append(point)
        }
        return appended
    }

    /// The history before throttling: append, then drop the oldest beyond the capacity.
    private func reference(_ input: [MotionMonitor.Point]) -> [MotionMonitor.Point] {
        var kept: [MotionMonitor.Point] = []
        for point in input {
            kept.append(point)
            let excess = kept.count - MotionMonitor.capacity
            if excess > 0 { kept.removeFirst(excess) }
        }
        return kept
    }

    /// What the chart drew before: the window's start from the last reading, then the readings after it.
    private func referenceFrame(_ kept: [MotionMonitor.Point]) -> MotionChartHistory.Frame {
        let start = max(0, (kept.last?.time ?? 0) - MotionMonitor.window)
        return MotionChartHistory.Frame(points: kept.filter { $0.time >= start }, start: start)
    }

    @Test func keepsEveryReadingBelowTheCapacity() async {
        // 50 per second for 3 s: 150 readings, all kept, all in the window.
        let input = await feed(.accelerometer, to: 3000, step: 20)
        #expect(input.count == 150)
        #expect(history.points(.accelerometer) == input)
        await advance(to: 3100)
        #expect(history.accelerometer == referenceFrame(input))
        #expect(history.accelerometer.points.count == 150)
    }

    @Test func trimsToTheCapacityAsBefore() async {
        // 50 per second for 10 s: 500 readings, the last 200 kept (as `MotionMonitor` did), the last 6 s drawn.
        let input = await feed(.gyroscope, to: 10_000, step: 20)
        #expect(input.count == 500)
        let kept = reference(input)
        #expect(kept.count == MotionMonitor.capacity)
        #expect(history.points(.gyroscope) == kept)
        #expect(history.points(.gyroscope).map(\.id) == Array(300..<500))
        await advance(to: 10_100)
        #expect(history.gyroscope == referenceFrame(kept))
        #expect(history.gyroscope.start == 9.98 - MotionMonitor.window)
        #expect(history.gyroscope.points.allSatisfy { $0.time >= history.gyroscope.start })
    }

    @Test func publishesAtMostTenTimesPerSecond() async {
        // 200 readings per second for 2 s.
        var publications: [Int] = []
        for milliseconds in stride(from: 0, to: 2000, by: 5) {
            await advance(to: milliseconds)
            let before = history.publicationCount
            history.append(point(at: milliseconds), to: .accelerometer)
            #expect(clock.waitingTaskCount <= 1, "one pending publication at most")
            if history.publicationCount != before { publications.append(milliseconds) }
            // A trailing publication runs while the clock moves to the next reading: recorded at its deadline.
        }
        await advance(to: 2100)
        // Leading publication at 0, then one at each 100 ms mark: 0, 100, …, 2000.
        #expect(history.publicationCount == 21)
        #expect(history.points(.accelerometer).count == MotionMonitor.capacity)
        #expect(history.accelerometer.points.last?.id == 399, "the last reading is drawn")
        #expect(publications == [0])
        #expect(!history.hasPendingPublication)
        #expect(clock.waitingTaskCount == 0)
    }

    @Test func publicationsAreAtLeastAnIntervalApart() async {
        // Irregular readings: record the clock at each publication.
        var instants: [Duration] = []
        var milliseconds = 0
        for gap in [0, 7, 3, 95, 1, 40, 250, 2, 2, 99, 101, 30, 30, 30, 30, 500, 1, 1] {
            milliseconds += gap
            let before = history.publicationCount
            await advance(to: milliseconds)
            if history.publicationCount != before { instants.append(clock.now - origin) }
            let beforeAppend = history.publicationCount
            history.append(point(at: milliseconds), to: .gyroscope)
            if history.publicationCount != beforeAppend { instants.append(clock.now - origin) }
        }
        await advance(to: milliseconds + 100)
        let total = history.publicationCount
        #expect(total >= instants.count)
        for (earlier, later) in zip(instants, instants.dropFirst()) {
            #expect(later - earlier >= MotionChartHistory.interval)
        }
        #expect(history.gyroscope.points.count == 18, "every reading drawn in the end")
        #expect(!history.hasPendingPublication)
    }

    @Test func trailingPublicationDeliversTheLastReading() async {
        let first = point(at: 0)
        history.append(first, to: .accelerometer)
        #expect(history.accelerometer.points == [first], "leading publication")
        #expect(!history.hasPendingPublication)

        await advance(to: 30)
        history.append(point(at: 30), to: .accelerometer)
        await advance(to: 60)
        let last = point(at: 60)
        history.append(last, to: .accelerometer)
        #expect(history.hasPendingPublication)
        while clock.waitingTaskCount == 0 { await Task.yield() }
        #expect(clock.waitingTaskCount == 1, "one task waits for the end of the interval")
        #expect(history.accelerometer.points == [first], "not before the end of the interval")
        #expect(history.points(.accelerometer).count == 3, "kept at once")

        await advance(to: 99)
        #expect(history.accelerometer.points.count == 1)
        await advance(to: 100)
        #expect(history.accelerometer.points.count == 3)
        #expect(history.accelerometer.points.last == last)
        #expect(history.publicationCount == 2)
        #expect(!history.hasPendingPublication)
    }

    @Test func nothingWaitsWithoutReadings() async {
        history.append(point(at: 0), to: .accelerometer)
        await advance(to: 5000)
        #expect(!history.hasPendingPublication)
        #expect(clock.waitingTaskCount == 0)
        #expect(history.publicationCount == 1)
        // The next reading after a silence is published at once.
        history.append(point(at: 5000), to: .accelerometer)
        #expect(history.publicationCount == 2)
        #expect(history.accelerometer.points.count == 2)
    }

    @Test func nothingIsPendingAfterSuspend() async {
        history.append(point(at: 0), to: .gyroscope)
        await advance(to: 30)
        history.append(point(at: 30), to: .gyroscope)
        #expect(history.hasPendingPublication)

        history.suspend()
        #expect(!history.hasPendingPublication)
        await settle()
        #expect(clock.waitingTaskCount == 0, "the cancelled publication left the clock")
        await advance(to: 1000)
        #expect(history.publicationCount == 1)
        #expect(history.gyroscope.points.count == 1, "the cancelled publication never ran")
        #expect(history.points(.gyroscope).count == 2, "the readings stay")
    }

    @Test func suspendAndResumeCyclesAccumulateNothing() async {
        var milliseconds = 0
        for _ in 0..<100 {
            history.append(point(at: milliseconds), to: .accelerometer)
            milliseconds += 10
            await advance(to: milliseconds)
            history.append(point(at: milliseconds), to: .accelerometer)
            #expect(clock.waitingTaskCount <= 1)
            history.suspend()
            await settle()
            milliseconds += 10
            await advance(to: milliseconds)
        }
        #expect(!history.hasPendingPublication)
        #expect(clock.waitingTaskCount == 0)
        // One leading publication per cycle, no trailing one.
        #expect(history.publicationCount == 100)
        #expect(history.points(.accelerometer).count == 200)
    }

    @Test func eachSensorHasItsOwnWindow() async {
        await feed(.gyroscope, to: 3000, step: 20)
        await feed(.accelerometer, from: 3000, to: 10_000, step: 20)
        await advance(to: 10_100)
        #expect(history.gyroscope.start == 0, "from the gyroscope's last reading (2.98 s)")
        #expect(history.gyroscope.points.count == 150)
        #expect(abs(history.accelerometer.start - (9.98 - MotionMonitor.window)) < 1e-9)

        // Accelerometer readings don't touch the gyroscope's frame, so they don't redraw its chart.
        let changed = Flag()
        withObservationTracking { _ = history.frame(.gyroscope) } onChange: { changed.set() }
        await feed(.accelerometer, from: 10_100, to: 11_000, step: 20)
        await advance(to: 11_100)
        #expect(!changed.isSet)
        history.append(point(at: 11_100), to: .gyroscope)
        await advance(to: 11_200)
        #expect(changed.isSet)
    }

    @Test func clearEmptiesTheChartAtOnce() async {
        history.append(point(at: 0), to: .accelerometer)
        await advance(to: 20)
        history.append(point(at: 20), to: .accelerometer)
        history.append(point(at: 20), to: .gyroscope)
        #expect(history.hasPendingPublication)

        history.clear(.accelerometer)
        #expect(history.accelerometer == MotionChartHistory.Frame(points: [], start: 0))
        #expect(history.points(.accelerometer).isEmpty)
        await advance(to: 100)
        #expect(history.accelerometer.points.isEmpty, "the pending publication doesn't bring it back")
        #expect(history.gyroscope.points.count == 1)
    }
}

private final class Flag: Sendable {
    private let value = Mutex(false)
    var isSet: Bool { value.withLock { $0 } }
    func set() { value.withLock { $0 = true } }
}
#endif
