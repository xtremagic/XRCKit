#if os(iOS)
import Foundation
import Observation
import Testing
@testable import XRCKit
import XRCKitTesting
@testable import XRCKitUI

/// What the Motion tab shows of the readings (`MotionMonitor.display`): numbers at most 10 times per second and
/// only when a shown text changes; what appears or goes, the position, Still, Calibrating… and the user's
/// actions at once; every reading still processed; nothing while the tab is hidden. On XRCKit's real engine
/// with a virtual remote and the simulator's manual clock, which also times the monitor's publications.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MotionDisplayTests {
    @MainActor struct Bench {
        let simulator: XRCSimulator
        let virtual: XRCVirtualRemote
        let remote: XRCRemote
        let clock: XRCVirtualClock
        let monitor: MotionMonitor

        var display: MotionMonitor.Display { monitor.display }
    }

    @MainActor final class Flag {
        var isSet = false
    }

    /// A publication of the display: when, and what it showed.
    struct Publication {
        let time: ContinuousClock.Instant
        let readout: MotionMonitor.Readout
    }

    private func bench() async throws -> Bench {
        let simulator = XRCSimulator()
        let virtual = simulator.addRemote(firmware: .v2_1_2)
        let remote = try await simulator.makeRemote(connectedTo: virtual)
        let clock = try #require(simulator.virtualClock)
        let monitor = MotionMonitor(remote: remote, log: EventLog(capacity: 500), clock: clock)
        await simulator.settle()
        return Bench(simulator: simulator, virtual: virtual, remote: remote, clock: clock, monitor: monitor)
    }

    private func showBothSensors(_ b: Bench) async {
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        b.monitor.isActive = true
        await b.simulator.settle()
    }

    /// At rest with a little noise: nearly every reading changes a shown number.
    private let noisyRest = XRCMotionScenario.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 1)

    /// Moves time forward in 10 ms steps, calling `check` after each, and returns the publications seen. A
    /// step with more than one publication is reported as a failure unless `allowsBursts`.
    private func record(_ b: Bench, for duration: Duration, allowsBursts: Bool = false,
                        check: () -> Void = {}) async -> [Publication] {
        var publications: [Publication] = []
        var count = b.display.publicationCount
        let end = b.clock.now + duration
        while b.clock.now < end {
            await b.simulator.advance(by: .milliseconds(10))
            let published = b.display.publicationCount - count
            if !allowsBursts { #expect(published <= 1, "\(published) publications within 10 ms") }
            if published > 0 { publications.append(Publication(time: b.clock.now, readout: b.display.readout)) }
            count = b.display.publicationCount
            check()
        }
        return publications
    }

    // MARK: At most 10 times per second

    @Test func numbersArePublishedAtMostTenTimesPerSecond() async throws {
        let b = try await bench()
        b.virtual.startMotion(noisyRest)
        await showBothSensors(b)
        await b.simulator.advance(by: .seconds(2))   // calibrated, rates steady
        let readings = b.monitor.accelerations.count + b.monitor.rotationRates.count

        let publications = await record(b, for: .seconds(3))

        let received = b.monitor.accelerations.count + b.monitor.rotationRates.count - readings
        #expect(received >= 115, "both sensors at about 20 readings per second: \(received)")
        #expect(publications.count >= 25 && publications.count <= 31, "\(publications.count) publications in 3 s")
        for (previous, next) in zip(publications, publications.dropFirst())
        where !next.readout.isTransition(from: previous.readout) {
            #expect(next.time - previous.time >= MotionMonitor.displayInterval,
                    "numbers published \(next.time - previous.time) apart")
        }
        // When the readings stop, the last values are shown: the trailing publication isn't lost.
        b.virtual.stopMotion()
        await b.simulator.advance(by: .milliseconds(150))
        #expect(b.display.readout == b.monitor.readout())
        #expect(!b.monitor.hasPendingDisplayPublication)
    }

    @Test func aTextIsPublishedOnlyWhenWhatItShowsChanges() async throws {
        let b = try await bench()
        b.virtual.startMotion(.flat())   // exact readings: nothing shown changes
        await showBothSensors(b)
        await b.simulator.advance(by: .seconds(3))
        #expect(b.display.hasOrientation)
        #expect(b.display.pitch == "+0°" && b.display.roll.hasSuffix("0°"))
        #expect(b.display.turned == "+0°" && b.display.turnSpeed == "Not turning")
        #expect(b.display.accelerometerRate == "20.0 readings/s" && b.display.gyroscopeRate == "20.0 readings/s")
        #expect(b.display.acceleration?.z == "+1.000 g" && b.display.rotationRate?.x == "+0.0 °/s")

        let count = b.display.publicationCount
        let readings = b.monitor.accelerations.count
        let changed = Flag()
        withObservationTracking {
            _ = (b.display.accelerometerRate, b.display.gyroscopeRate, b.display.acceleration, b.display.rotationRate)
            _ = (b.display.hasOrientation, b.display.position, b.display.isStill, b.display.pitch, b.display.roll)
            _ = (b.display.turned, b.display.turnSpeed, b.display.figureDescription)
        } onChange: {
            Task { @MainActor in changed.isSet = true }
        }
        await b.simulator.advance(by: .seconds(2))

        #expect(b.monitor.accelerations.count - readings >= 39, "readings keep coming")
        #expect(b.display.publicationCount == count, "nothing shown changed: no publication")
        #expect(!changed.isSet, "no view updated")
        b.virtual.stopMotion()
    }

    // MARK: At once

    @Test func stillnessPositionAndCalibrationShowAtOnce() async throws {
        let b = try await bench()
        // Flat (calibration), then stood upright in 0.6 s, then still.
        b.virtual.startMotion(XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.change(from: .faceUp, to: .upright, over: .milliseconds(600)))
            .then(.still(.upright, for: .seconds(2)))
            .then(.change(from: .upright, to: .faceUp, over: .milliseconds(600)))
            .then(.flat()))
        await showBothSensors(b)
        var positions: Set<XRCOrientation.Position> = []
        var stillness: Set<Bool> = []
        var calibration: Set<Bool> = []
        _ = await record(b, for: .seconds(6), allowsBursts: true) {
            guard let attitude = b.monitor.attitude else { return }
            let orientation = b.remote.motion.orientation
            #expect(b.display.hasOrientation == (orientation != nil))
            if let orientation {
                #expect(b.display.position == orientation.position, "the badge shows the position at once")
                #expect(b.display.isStill == orientation.isStill, "Still or Moving at once")
                positions.insert(orientation.position)
                stillness.insert(orientation.isStill)
            }
            #expect((b.display.turned == "Calibrating…") == !attitude.isCalibrated, "Calibrating… comes and goes at once")
            calibration.insert(attitude.isCalibrated)
        }
        #expect(positions.isSuperset(of: [.faceUp, .upright]))
        #expect(stillness == [true, false])
        #expect(calibration == [true, false])
        b.virtual.stopMotion()
    }

    @Test func theUsersActionsShowAtOnce() async throws {
        let b = try await bench()
        b.virtual.startMotion(XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 90, for: .milliseconds(500)))
            .then(.flat()))
        await showBothSensors(b)
        await b.simulator.advance(by: .seconds(3))
        let turned = try #require(Double(b.display.turned.dropLast()))
        #expect(turned >= 30 && turned <= 50, "turned \(b.display.turned)")
        // Just after a publication: a number would wait for the end of the interval.
        b.virtual.startMotion(noisyRest)
        _ = await record(b, for: .milliseconds(300))
        let count = b.display.publicationCount
        while b.display.publicationCount == count { await b.simulator.advance(by: .milliseconds(10)) }

        b.monitor.resetOrientation()
        #expect(b.display.turned == "+0°", "Reset Orientation shows at once")
        #expect(b.display.figureDescription == "Face up, turned 0 degrees")

        b.monitor.isGyroscopeOn = false
        #expect(b.display.turned == "Needs the gyroscope" && b.display.turnSpeed == "Needs the gyroscope")
        #expect(b.display.rotationRate == nil)
        await b.simulator.settle()   // XRCKit clears its gyroscope values when the stream has ended
        #expect(b.display.gyroscopeRate == nil)

        b.monitor.isGyroscopeOn = true
        #expect(b.display.turnSpeed == "Waiting for readings")

        b.monitor.isAccelerometerOn = false
        #expect(!b.display.hasOrientation && b.display.acceleration == nil)
        #expect(b.display.readout.turned == nil, "no figure, no Turned")
        await b.simulator.settle()
        #expect(b.display.accelerometerRate == nil)
        b.virtual.stopMotion()
    }

    @Test func aDisconnectionShowsAtOnce() async throws {
        let b = try await bench()
        b.virtual.startMotion(noisyRest)
        await showBothSensors(b)
        await b.simulator.advance(by: .seconds(2))
        #expect(b.display.accelerometerRate != nil && b.display.acceleration != nil)
        b.virtual.leaveRange()
        await b.simulator.advance(by: .seconds(1))
        #expect(b.remote.motion.accelerometerState == .waiting)
        #expect(b.display.accelerometerRate == nil && b.display.gyroscopeRate == nil)
        #expect(b.display.acceleration == nil && b.display.rotationRate == nil && !b.display.hasOrientation)
        b.virtual.stopMotion()
    }

    // MARK: The figure's own row

    @Test func theFigureMovesWithoutRepublishingTheSection() async throws {
        let b = try await bench()
        b.virtual.startMotion(XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 60, for: .seconds(3)))
            .then(.flat()))
        await showBothSensors(b)
        await b.simulator.advance(by: .seconds(2))
        #expect(b.display.figure == .init(followsTurns: true, isCalibrated: true))
        // What the section's structure and footer read.
        let changed = Flag()
        withObservationTracking {
            _ = (b.display.figure, b.display.hasOrientation)
        } onChange: {
            Task { @MainActor in changed.isSet = true }
        }
        var attitudes = 0
        var last = b.monitor.attitude
        _ = await record(b, for: .seconds(1)) {
            if b.monitor.attitude != last { attitudes += 1 }
            last = b.monitor.attitude
        }
        #expect(attitudes >= 15, "the figure turns: \(attitudes) attitudes in 1 s")
        #expect(!changed.isSet, "the section isn't updated by the figure's motion")

        // The row goes with the attitude, at once.
        b.monitor.isAccelerometerOn = false
        #expect(b.monitor.attitude == nil && b.display.figure == nil)
        b.monitor.isAccelerometerOn = true
        await b.simulator.advance(by: .milliseconds(100))
        #expect(b.monitor.attitude != nil && b.display.figure != nil)
        b.virtual.stopMotion()
    }

    // MARK: Every reading still processed

    @Test func everyReadingIsProcessedWhateverIsShown() async throws {
        let b = try await bench()
        b.virtual.startMotion(XRCMotionScenario.flat(for: .milliseconds(1500))
            .then(.rotation(around: XRCMotionVector(x: 0, y: 0, z: 1), degreesPerSecond: 60, for: .seconds(2)))
            .then(.flat()))
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        b.monitor.isActive = true
        // Another consumer's streams, opened at the same instant: they receive the same readings.
        let accelerations = b.remote.motion.accelerations()
        let rotationRates = b.remote.motion.rotationRates()
        let counts = Counts()
        let accelerometer = Task { for await _ in accelerations { counts.accelerations += 1 } }
        let gyroscope = Task { for await _ in rotationRates { counts.rotationRates += 1 } }
        await b.simulator.settle()
        await b.simulator.advance(by: .seconds(4))

        // Each reading the monitor keeps went through `receivedAcceleration` / `receivedRotationRate`: one call
        // of the figure's estimator per reading.
        #expect(counts.accelerations >= 79 && counts.rotationRates >= 79)
        #expect(b.monitor.accelerations.count == counts.accelerations)
        #expect(b.monitor.rotationRates.count == counts.rotationRates)
        #expect(b.display.publicationCount <= 41 + 10, "at most 10 per second, plus transitions")
        accelerometer.cancel()
        gyroscope.cancel()
        b.virtual.stopMotion()
    }

    @MainActor final class Counts {
        var accelerations = 0
        var rotationRates = 0
    }

    // MARK: Hidden

    @Test func nothingIsPendingOrPublishedOnceHidden() async throws {
        let b = try await bench()
        // Another consumer keeps both sensors on: XRCKit's values keep changing.
        let accelerations = b.remote.motion.accelerations()
        let rotationRates = b.remote.motion.rotationRates()
        let other = Task {
            for await _ in accelerations {}
        }
        let otherGyroscope = Task {
            for await _ in rotationRates {}
        }
        b.virtual.startMotion(noisyRest)
        await showBothSensors(b)
        await b.simulator.advance(by: .seconds(2))

        b.monitor.isActive = false
        #expect(b.display.readout == MotionMonitor.Readout(), "hidden at once: nothing shown")
        #expect(!b.monitor.hasPendingDisplayPublication)
        #expect(!b.monitor.chartHistory.hasPendingPublication)
        let count = b.display.publicationCount
        let observations = b.monitor.displayObservationCount
        await b.simulator.advance(by: .seconds(2))
        #expect(b.display.publicationCount == count, "nothing published while hidden")
        #expect(b.monitor.displayObservationCount <= observations + 1, "nothing computed while hidden")
        #expect(!b.monitor.hasPendingDisplayPublication)
        #expect(b.remote.motion.acceleration != nil, "the other consumer still receives readings")
        other.cancel()
        otherGyroscope.cancel()
        b.virtual.stopMotion()
    }

    @Test func aHundredReturnsAccumulateNothing() async throws {
        let b = try await bench()
        b.virtual.startMotion(noisyRest)
        b.monitor.isAccelerometerOn = true
        b.monitor.isGyroscopeOn = true
        await b.simulator.settle()
        let waitingHidden = b.clock.waitingTaskCount

        // One return: the work of one second shown.
        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .seconds(2))
        var observations = b.monitor.displayObservationCount
        var count = b.display.publicationCount
        await b.simulator.advance(by: .seconds(1))
        let observationsOnce = b.monitor.displayObservationCount - observations
        let publicationsOnce = b.display.publicationCount - count
        b.monitor.isActive = false
        await b.simulator.settle()

        for cycle in 0..<100 {
            b.monitor.isActive = true
            await b.simulator.advance(by: .milliseconds(cycle % 3 == 0 ? 120 : 30))
            b.monitor.isActive = false
            #expect(!b.monitor.hasPendingDisplayPublication)
            await b.simulator.advance(by: .milliseconds(20))
        }
        await b.simulator.settle()
        #expect(b.clock.waitingTaskCount == waitingHidden, "no publication waits on the clock")
        #expect(!b.monitor.hasPendingDisplayPublication && !b.monitor.chartHistory.hasPendingPublication)

        b.monitor.isActive = true
        await b.simulator.settle()
        await b.simulator.advance(by: .seconds(2))
        #expect(b.clock.waitingTaskCount <= waitingHidden + 2, "at most one pending publication each")
        observations = b.monitor.displayObservationCount
        count = b.display.publicationCount
        await b.simulator.advance(by: .seconds(1))
        let observationsAfter = b.monitor.displayObservationCount - observations
        let publicationsAfter = b.display.publicationCount - count
        #expect(abs(observationsAfter - observationsOnce) <= 2, "\(observationsAfter) against \(observationsOnce)")
        #expect(abs(publicationsAfter - publicationsOnce) <= 2, "\(publicationsAfter) against \(publicationsOnce)")
        #expect(publicationsAfter <= 11)
        b.monitor.isActive = false
        b.virtual.stopMotion()
    }

    // MARK: Readout

    @Test func transitionsAreWhatAppearsOrGoesNotNumbers() {
        var shown = MotionMonitor.Readout()
        shown.accelerometerRate = "20.0 readings/s"
        shown.orientation = .init(position: .faceUp, isStill: true, pitch: "+0°", roll: "+0°")
        shown.turned = .measure("+0°")
        shown.turnSpeed = .measure("Not turning")
        shown.figureDescription = "Face up, turned 0 degrees"

        var numbers = shown
        numbers.accelerometerRate = "19.5 readings/s"
        numbers.orientation?.pitch = "+3°"
        numbers.turned = .measure("+12°")
        numbers.turnSpeed = .measure("+30 °/s")
        numbers.figureDescription = "Face up, turned 12 degrees"
        #expect(!numbers.isTransition(from: shown))

        var moving = shown
        moving.orientation?.isStill = false
        #expect(moving.isTransition(from: shown))
        var upright = shown
        upright.orientation?.position = .upright
        #expect(upright.isTransition(from: shown))
        var calibrating = shown
        calibrating.turned = .note("Calibrating…")
        #expect(calibrating.isTransition(from: shown))
        var gone = shown
        gone.accelerometerRate = nil
        #expect(gone.isTransition(from: shown))
    }
}
#endif
