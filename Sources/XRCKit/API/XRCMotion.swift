import Foundation
import Observation

/// The remote's accelerometer and gyroscope, and what XRCKit computes from them.
///
/// Use it through ``XRCRemote/motion``. Nothing is measured until you ask: each sensor is turned on while
/// at least one stream needs it, and off when the last one ends. Several streams share one Bluetooth
/// subscription per sensor.
///
/// ```swift
/// for await orientation in remote.motion.orientationChanges() {
///     if orientation.position == .faceDown { reveal() }
/// }
/// ```
///
/// While a stream runs, the properties hold the latest values, for SwiftUI. They're `nil` while no stream
/// needs the sensor and while the remote isn't connected. See <doc:UsingMotion>.
@MainActor
@Observable
public final class XRCMotion {
    /// The latest accelerometer reading, in g, while a stream needs the accelerometer.
    public private(set) var acceleration: XRCMotionSample?
    /// The latest gyroscope reading, in degrees per second, while a stream needs the gyroscope.
    public private(set) var rotationRate: XRCMotionSample?
    /// The latest orientation, computed at each accelerometer reading, while a stream needs the
    /// accelerometer. `nil` until the direction of gravity is known.
    public private(set) var orientation: XRCOrientation?
    /// Whether XRCKit receives the accelerometer's readings, and why not.
    public private(set) var accelerometerState: XRCSensorState = .off
    /// Whether XRCKit receives the gyroscope's readings, and why not.
    public private(set) var gyroscopeState: XRCSensorState = .off
    /// Accelerometer readings received per second over the last two seconds, measured on this device.
    /// `nil` while the accelerometer is off or before two readings.
    public private(set) var accelerometerRate: Double?
    /// Gyroscope readings received per second over the last two seconds; `nil` like ``accelerometerRate``.
    public private(set) var gyroscopeRate: Double?

    /// How readings become an ``XRCOrientation``. A change applies from the next reading, starting from the
    /// current position: the same position isn't reported again. The defaults are provisional: see
    /// ``XRCOrientationSettings``.
    public var orientationSettings = XRCOrientationSettings() {
        didSet {
            estimator.apply(orientationSettings)
        }
    }

    // MARK: Private state

    @ObservationIgnored weak var remote: XRCRemote?
    @ObservationIgnored private var accelerometer = Channel(sensor: .accelerometer)
    @ObservationIgnored private var gyroscope = Channel(sensor: .gyroscope)
    @ObservationIgnored private var accelerationStreams: [UUID: AsyncStream<XRCMotionSample>.Continuation] = [:]
    @ObservationIgnored private var rotationStreams: [UUID: AsyncStream<XRCMotionSample>.Continuation] = [:]
    @ObservationIgnored private var orientationStreams: [UUID: AsyncStream<XRCOrientation>.Continuation] = [:]
    @ObservationIgnored private var turnStreams: [UUID: TurnStream] = [:]
    /// Open motion streams (resource tests).
    var streamCount: Int {
        accelerationStreams.count + rotationStreams.count + orientationStreams.count + turnStreams.count
    }
    @ObservationIgnored private var estimator = OrientationEstimator(settings: XRCOrientationSettings())
    /// The position and stillness last delivered by ``orientationChanges()``.
    @ObservationIgnored private var lastChange: (position: XRCOrientation.Position, isStill: Bool)?
    @ObservationIgnored private var accelerometerMeter = RateMeter()
    @ObservationIgnored private var gyroscopeMeter = RateMeter()
    /// Readings dropped because their value wasn't three finite Float32.
    @ObservationIgnored private(set) var invalidReadings = 0

    /// Readings kept for a slow consumer of a reading stream; older ones are dropped.
    static let sampleBuffer = 32
    /// Orientations kept for a slow consumer of ``orientationChanges()``.
    static let orientationBuffer = 8

    /// A stream of turns and its own detector.
    struct TurnStream {
        let continuation: AsyncStream<XRCTurn>.Continuation
        let settings: XRCTurnSettings
        var detector: XRCTurnDetector
    }

    enum Sensor {
        case accelerometer, gyroscope

        var attribute: UUID { self == .accelerometer ? GATT.accelerometer : GATT.gyroscope }
        var feature: XRCFeature { self == .accelerometer ? .accelerometer : .gyroscope }
    }

    /// The subscription of one sensor on the current connection.
    struct Channel {
        let sensor: Sensor
        /// Whether notifications are on for the current connection; nil while unknown (a new connection,
        /// possibly restored by the system with notifications still on).
        var applied: Bool?
        /// A change is being sent; the next one waits for its end.
        var isChanging = false
        /// The last change failed on this connection; tried again when a stream asks or at the next
        /// connection.
        var failed = false
        /// Changes when the connection ends, so that a late answer is ignored.
        var token = UUID()
    }

    init() {}

    deinit {
        // Ends every stream, so that no consumer waits forever on a remote that no longer exists.
        for continuation in accelerationStreams.values { continuation.finish() }
        for continuation in rotationStreams.values { continuation.finish() }
        for continuation in orientationStreams.values { continuation.finish() }
        for stream in turnStreams.values { stream.continuation.finish() }
    }

    // MARK: Streams

    /// Accelerometer readings, in g, in the remote's axes, as they arrive (about 20 per second with
    /// firmware 2.1.x, irregularly).
    ///
    /// The accelerometer is on while at least one stream needs it. The stream continues across
    /// disconnections, without readings meanwhile, and ends when its task is cancelled. At most the 32 most
    /// recent unread readings are kept.
    public func accelerations() -> AsyncStream<XRCMotionSample> {
        let (stream, continuation) = AsyncStream<XRCMotionSample>.makeStream(bufferingPolicy: .bufferingNewest(Self.sampleBuffer))
        let id = UUID()
        accelerationStreams[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.removeStream(id) }
        }
        streamsChanged(.accelerometer, added: true)
        return stream
    }

    /// Gyroscope readings, in degrees per second, in the remote's axes, as they arrive. Like
    /// ``accelerations()``, for the gyroscope.
    public func rotationRates() -> AsyncStream<XRCMotionSample> {
        let (stream, continuation) = AsyncStream<XRCMotionSample>.makeStream(bufferingPolicy: .bufferingNewest(Self.sampleBuffer))
        let id = UUID()
        rotationStreams[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.removeStream(id) }
        }
        streamsChanged(.gyroscope, added: true)
        return stream
    }

    /// The orientation each time its ``XRCOrientation/position`` or ``XRCOrientation/isStill`` changes,
    /// starting with the current one if it is known.
    ///
    /// Uses the accelerometer, like ``accelerations()``. Angles change continuously: read ``orientation``
    /// for them.
    public func orientationChanges() -> AsyncStream<XRCOrientation> {
        let (stream, continuation) = AsyncStream<XRCOrientation>.makeStream(bufferingPolicy: .bufferingNewest(Self.orientationBuffer))
        let id = UUID()
        orientationStreams[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.removeStream(id) }
        }
        if let orientation { continuation.yield(orientation) }
        streamsChanged(.accelerometer, added: true)
        return stream
    }

    /// **Experimental.** The remote's turns around the vertical, as ``XRCTurnDetector`` recognizes them with
    /// `settings`, each one shortly after the remote stops turning.
    ///
    /// Uses the accelerometer and the gyroscope, like ``accelerations()`` and ``rotationRates()``. Each stream
    /// has its own detector. A turn interrupted by a disconnection isn't reported. See <doc:DetectingTurns>.
    public func turns(settings: XRCTurnSettings = .standard) -> AsyncStream<XRCTurn> {
        let (stream, continuation) = AsyncStream<XRCTurn>.makeStream(bufferingPolicy: .bufferingNewest(Self.orientationBuffer))
        let id = UUID()
        turnStreams[id] = TurnStream(continuation: continuation, settings: settings,
                                     detector: XRCTurnDetector(settings: settings))
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.removeStream(id) }
        }
        streamsChanged(.accelerometer, added: true)
        streamsChanged(.gyroscope, added: true)
        return stream
    }

    private func removeStream(_ id: UUID) {
        if turnStreams.removeValue(forKey: id) != nil {
            streamsChanged(.accelerometer, added: false)
            streamsChanged(.gyroscope, added: false)
        } else if accelerationStreams.removeValue(forKey: id) != nil || orientationStreams.removeValue(forKey: id) != nil {
            streamsChanged(.accelerometer, added: false)
        } else if rotationStreams.removeValue(forKey: id) != nil {
            streamsChanged(.gyroscope, added: false)
        }
    }

    private func isWanted(_ sensor: Sensor) -> Bool {
        switch sensor {
        case .accelerometer: !accelerationStreams.isEmpty || !orientationStreams.isEmpty || !turnStreams.isEmpty
        case .gyroscope: !rotationStreams.isEmpty || !turnStreams.isEmpty
        }
    }

    private func streamsChanged(_ sensor: Sensor, added: Bool) {
        if added {
            // A stream asking again is a reason to retry a failed change.
            mutate(sensor) { $0.failed = false }
        } else if !isWanted(sensor) {
            clearValues(sensor)
        }
        reconcile(sensor)
    }

    /// The attributes whose notifications motion streams use now.
    var activeAttributes: Set<UUID> {
        var attributes: Set<UUID> = []
        if isWanted(.accelerometer) { attributes.insert(GATT.accelerometer) }
        if isWanted(.gyroscope) { attributes.insert(GATT.gyroscope) }
        return attributes
    }

    // MARK: Connection

    /// The connection is ready: notifications are set as the streams need them.
    func connectionReady() {
        reconcile(.accelerometer)
        reconcile(.gyroscope)
    }

    /// A maintenance session of this remote ended with the connection still up: streams that waited for it
    /// get their notifications.
    func maintenanceEnded() {
        reconcile(.accelerometer)
        reconcile(.gyroscope)
    }

    /// The connection ended: the remote drops its subscriptions with it.
    func connectionEnded() {
        for sensor in [Sensor.accelerometer, .gyroscope] {
            mutate(sensor) { $0 = Channel(sensor: sensor) }
            clearValues(sensor)
            setState(sensor, isWanted(sensor) ? .waiting : .off)
        }
    }

    private func reconcile(_ sensor: Sensor) {
        let wanted = isWanted(sensor)
        let channel = self.channel(sensor)
        guard let remote, let link = remote.link, link.isReady else {
            setState(sensor, wanted ? .waiting : .off)
            return
        }
        guard link.generation != .unsupported, link.capabilities.supports(sensor.feature) else {
            setState(sensor, wanted ? .unsupported : .off)
            return
        }
        if channel.isChanging { return }   // reconciled again when the change ends
        if channel.failed, wanted { return }
        if channel.applied == wanted {
            setState(sensor, wanted ? .on : .off)
            return
        }
        if wanted, remote.isInMaintenance {
            if !isHeldByMaintenance(sensor) {
                // The session turned these notifications on: they're shared, and its end leaves them on for
                // the streams that still need them.
                mutate(sensor) { $0.applied = true }
                setState(sensor, .on)
            } else {
                // Nothing new is turned on under a maintenance session: the stream waits for its end. This
                // remote's own session reconciles when it ends (`maintenanceEnded()`), a reconnection does
                // too; a session opened through another `XRCRemote` of the process is asked to.
                if remote.maintenance?.isOpen != true {
                    XRCMaintenanceSession.reconcileAtEnd(of: link.id, self)
                }
                setState(sensor, .waiting)
            }
            return
        }
        if !wanted, remote.maintenance?.uses(sensor.attribute) == true {
            // An open maintenance session receives these notifications too: it turns them off when it ends.
            mutate(sensor) { $0.applied = false }
            setState(sensor, .off)
            return
        }
        setState(sensor, wanted ? .starting : .off)
        mutate(sensor) { $0.isChanging = true }
        let token = channel.token
        let central = remote.backend.central
        let id = link.id
        // A maintenance session that just ended may still be turning these notifications off.
        let teardown = remote.maintenanceTeardown
        Task { [weak self] in
            await teardown?.value
            // A maintenance session may have opened meanwhile: nothing is turned on under it.
            if wanted, let self, self.isHeldByMaintenance(sensor) {
                self.changeDeferred(sensor, token: token)
                return
            }
            let result: Result<Void, XRCError>
            do throws(XRCError) {
                try await central.setNotifications(wanted, for: sensor.attribute, on: id)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            self?.changeEnded(sensor, enabled: wanted, result: result, token: token)
        }
    }

    /// Whether a maintenance session, open on this remote, keeps the sensor from being turned on.
    private func isHeldByMaintenance(_ sensor: Sensor) -> Bool {
        guard let remote, remote.isInMaintenance else { return false }
        return remote.maintenance?.uses(sensor.attribute) != true
    }

    /// A change not sent because a session opened before it could be: reconciled again (the stream waits).
    private func changeDeferred(_ sensor: Sensor, token: UUID) {
        guard channel(sensor).token == token else { return }
        mutate(sensor) { $0.isChanging = false }
        reconcile(sensor)
    }

    private func changeEnded(_ sensor: Sensor, enabled: Bool, result: Result<Void, XRCError>, token: UUID) {
        guard channel(sensor).token == token else { return }   // from a connection that ended
        mutate(sensor) { $0.isChanging = false }
        switch result {
        case .success:
            mutate(sensor) { $0.applied = enabled }
            reconcile(sensor)
        case .failure(let error):
            remote?.logMotion("\(sensor.feature) notifications couldn't be turned \(enabled ? "on" : "off"): \(error)")
            mutate(sensor) { $0.applied = nil }
            if enabled, isWanted(sensor) {
                // Not retried in a loop: a new stream or the next connection tries again.
                mutate(sensor) { $0.failed = true }
                setState(sensor, .failed(error))
            } else if isWanted(sensor) {
                reconcile(sensor)   // turning off failed, but a stream asks again meanwhile
            } else {
                setState(sensor, .off)
            }
        }
    }

    // MARK: Readings

    /// A notification of the ready connection.
    func received(_ value: Data, from attribute: UUID, at time: ContinuousClock.Instant) {
        let sensor: Sensor = attribute == GATT.accelerometer ? .accelerometer : .gyroscope
        // Readings nobody asked for (a subscription left by a previous session) are ignored.
        guard isWanted(sensor) else { return }
        guard let sensorValue = MotionCodec.decode(value) else {
            invalidReadings += 1
            remote?.logMotion("\(sensor.feature) reading ignored: \(value.count) bytes")
            return
        }
        let sample = XRCMotionSample(value: MotionAxes.remoteAxes(from: sensorValue), sensorValue: sensorValue,
                                     receivedAt: time)
        switch sensor {
        case .accelerometer:
            acceleration = sample
            accelerometerRate = accelerometerMeter.record(time)
            for continuation in accelerationStreams.values { continuation.yield(sample) }
            for id in turnStreams.keys { turnStreams[id]?.detector.acceleration(sample) }
            updateOrientation(with: sample)
        case .gyroscope:
            rotationRate = sample
            gyroscopeRate = gyroscopeMeter.record(time)
            for continuation in rotationStreams.values { continuation.yield(sample) }
            for id in turnStreams.keys {
                if let turn = turnStreams[id]?.detector.rotationRate(sample) {
                    turnStreams[id]?.continuation.yield(turn)
                }
            }
        }
    }

    private func updateOrientation(with sample: XRCMotionSample) {
        guard let next = estimator.update(sample.value, at: sample.receivedAt) else { return }
        orientation = next
        if lastChange?.position != next.position || lastChange?.isStill != next.isStill {
            lastChange = (next.position, next.isStill)
            for continuation in orientationStreams.values { continuation.yield(next) }
        }
    }

    private func clearValues(_ sensor: Sensor) {
        switch sensor {
        case .accelerometer:
            acceleration = nil
            orientation = nil
            accelerometerRate = nil
            accelerometerMeter = RateMeter()
            estimator = OrientationEstimator(settings: orientationSettings)
            lastChange = nil
        case .gyroscope:
            rotationRate = nil
            gyroscopeRate = nil
            gyroscopeMeter = RateMeter()
            for (id, stream) in turnStreams {
                turnStreams[id]?.detector = XRCTurnDetector(settings: stream.settings)
            }
        }
    }

    // MARK: Helpers

    private func channel(_ sensor: Sensor) -> Channel {
        sensor == .accelerometer ? accelerometer : gyroscope
    }

    private func mutate(_ sensor: Sensor, _ change: (inout Channel) -> Void) {
        switch sensor {
        case .accelerometer: change(&accelerometer)
        case .gyroscope: change(&gyroscope)
        }
    }

    private func setState(_ sensor: Sensor, _ state: XRCSensorState) {
        switch sensor {
        case .accelerometer: if accelerometerState != state { accelerometerState = state }
        case .gyroscope: if gyroscopeState != state { gyroscopeState = state }
        }
    }
}

/// Whether XRCKit receives a sensor's readings.
@nonexhaustive
public enum XRCSensorState: Hashable, Sendable, CustomStringConvertible {
    /// No stream needs the sensor: XRCKit doesn't ask the remote for it.
    case off
    /// A stream needs the sensor; the remote isn't connected, or a maintenance session is open on it. Readings
    /// start once it is connected and no maintenance session is open.
    case waiting
    /// XRCKit is asking the remote for readings.
    case starting
    /// The remote accepted the subscription: readings arrive about 20 times per second. Firmware 2.1.x can
    /// drop a subscription it acknowledged when it is flooded with commands; the readings then don't come,
    /// which the rate (`nil`) shows.
    case on
    /// The connected remote doesn't have this sensor, or XRCKit can't use its firmware.
    case unsupported
    /// The remote refused or didn't answer. XRCKit tries again when a new stream asks for the sensor and
    /// at the next connection.
    case failed(XRCError)

    public var description: String {
        switch self {
        case .off: "off"
        case .waiting: "waiting for the remote"
        case .starting: "starting"
        case .on: "on"
        case .unsupported: "unsupported"
        case .failed(let error): "failed: \(error)"
        }
    }
}

/// Readings per second over a sliding window, from their reception times. Bounded memory.
struct RateMeter {
    static let window: Duration = .seconds(2)
    static let capacity = 128
    private var times: [ContinuousClock.Instant] = []

    /// Records a reading; returns the rate, or nil before two readings within the window.
    mutating func record(_ time: ContinuousClock.Instant) -> Double? {
        times.append(time)
        let start = time - Self.window
        if let first = times.firstIndex(where: { $0 >= start }), first > 0 { times.removeFirst(first) }
        if times.count > Self.capacity { times.removeFirst(times.count - Self.capacity) }
        guard times.count >= 2, let oldest = times.first else { return nil }
        let span = time - oldest
        guard span > .zero else { return nil }
        let seconds = Double(span.components.seconds) + Double(span.components.attoseconds) / 1e18
        return Double(times.count - 1) / seconds
    }
}
