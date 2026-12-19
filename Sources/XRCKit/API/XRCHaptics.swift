import Foundation
import Observation

/// The remote's vibrations: simple vibrations, patterns, library effects, and their playback.
///
/// Use it through ``XRCRemote/haptics``. One playback at a time: while one is in progress
/// (``isPlaying``), or is being sent to the remote, ``play(_:)`` and ``XRCRemote/identify()`` throw
/// ``XRCError/busy`` and send nothing.
/// Nothing is queued, so a vibration never starts later than you asked.
///
/// ```swift
/// try await remote.haptics.play(.doublePulse)
/// try await remote.haptics.waitUntilFinished()
/// ```
///
/// A playback starts when the remote accepts it and ends when the remote reports its end. A remote that
/// doesn't report it, or doesn't within a time limit, ends it on XRCKit's side only: see
/// ``XRCHapticPlayback/End``. No firmware so far can stop a vibration once accepted: cancelling the calling
/// task, or ending the connection, never stops the motor. See <doc:UsingHaptics>.
@MainActor
@Observable
public final class XRCHaptics {
    /// The playback in progress, from the moment the remote accepted it until its end.
    public private(set) var current: XRCHapticPlayback?
    /// The latest playback that ended, with how it ended.
    public private(set) var lastPlayback: XRCHapticPlayback?

    /// True while a playback is in progress.
    public var isPlaying: Bool { current != nil }

    /// What the selected remote's haptics can do, from its latest connection (kept while disconnected,
    /// like ``XRCRemote/device``); ``XRCHapticCapabilities/none`` before the first connection.
    public var capabilities: XRCHapticCapabilities { XRCHapticCapabilities(remote?.device) }

    // MARK: Private state

    @ObservationIgnored weak var remote: XRCRemote?
    /// A command being sent: set before the first write, so that a concurrent call is refused.
    @ObservationIgnored private var reservation: UUID?
    @ObservationIgnored private var active: Active?
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// End reports received while a command was being sent, before XRCKit recorded it as accepted.
    @ObservationIgnored private var earlyReports = 0
    /// End reports still owed by playbacks that reached their time limit, or by vibrations a maintenance
    /// session started: a late one must not end the next playback early. Ignored after `staleReportsExpiry`,
    /// and once the playback in progress could have ended (a lost report must not shift every later one).
    @ObservationIgnored private var staleReports = 0
    @ObservationIgnored private var staleReportsExpiry: ContinuousClock.Instant?
    @ObservationIgnored private var finishWaiters: [UUID: CheckedContinuation<Result<XRCHapticPlayback?, XRCError>, Never>] = [:]
    @ObservationIgnored private var idleWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Haptic writes sent to the remote and not answered yet (``play(_:)``, ``XRCRemote/identify()``).
    @ObservationIgnored private var writesInFlight = 0
    @ObservationIgnored private var sentWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Calls waiting for a playback or for a write (resource tests).
    var waiterCount: Int { finishWaiters.count + idleWaiters.count + sentWaiters.count }

    /// Added to the expected duration to give the time limit for an end report. Not a measured value.
    @ObservationIgnored package var endMargin: Duration = .seconds(1)
    /// Counted for each library effect whose length isn't documented, in the time limit. Chosen above any
    /// expected effect length; not measured: to revisit with measurements on the final hardware.
    @ObservationIgnored package var unknownEffectAllowance: Duration = .seconds(2)

    struct Active {
        let epoch: Int
        let reportsEnd: Bool
        /// Commands whose end the remote reports, sent and accepted.
        var sent = 0
        var received = 0
        /// False while ``XRCRemote/identify()`` is still sending pulses.
        var isComplete: Bool
        var estimatedEnd: ContinuousClock.Instant
        var deadline: ContinuousClock.Instant
    }

    init() {}

    // MARK: Public API

    /// True if the selected remote can play `pattern` (at least one of its versions), from its latest
    /// connection; false before the first connection.
    public func supports(_ pattern: XRCHapticPattern) -> Bool {
        guard let device = remote?.device else { return false }
        return Self.rendering(of: pattern, for: device.capabilities) != nil
    }

    /// The version of `pattern` the selected remote would play, from its latest connection; `nil` if it can
    /// play none, or before the first connection.
    public func version(of pattern: XRCHapticPattern) -> XRCHapticPlayback.Version? {
        guard let device = remote?.device, let rendering = Self.rendering(of: pattern, for: device.capabilities) else {
            return nil
        }
        if case .effects = rendering { return .effects }
        return .vibrationSteps
    }

    /// How long the selected remote should play `pattern`, final pulse included (firmware 2.1.x); `nil` if it
    /// can't play it or before the first connection.
    public func expectedDuration(of pattern: XRCHapticPattern) -> XRCHapticDuration? {
        guard let device = remote?.device, let rendering = Self.rendering(of: pattern, for: device.capabilities) else {
            return nil
        }
        return Self.expectedDuration(of: rendering, finalPulse: XRCHapticCapabilities(device).finalPulse)
    }

    /// Plays a pattern.
    ///
    /// Returns once the remote has accepted it; the playback then runs on the remote (``current``). Use
    /// ``waitUntilFinished()`` to wait for its end. The pattern's bytes are checked once more just before
    /// they are written.
    ///
    /// If the calling task is cancelled before the remote accepted the pattern, the rest isn't sent and the
    /// call throws ``XRCError/cancelled``; once accepted, nothing can stop it.
    /// - Throws: ``XRCError/busy`` while a playback is in progress or the remote is reserved for another
    ///   operation;
    ///   ``XRCError/unsupported(_:)`` if the remote can play none of the pattern's versions (for example
    ///   ``XRCFeature/vibrationPauses`` for vibration steps with a pause, on firmware 2.1.x);
    ///   ``XRCError/cancelled``; ``XRCError/notConnected``, ``XRCError/noSelection``,
    ///   ``XRCError/incompatibleFirmware``, ``XRCError/bluetoothUnavailable(_:)``,
    ///   ``XRCError/invalidArgument(_:)`` or ``XRCError/communicationFailed(_:)``.
    @discardableResult
    public func play(_ pattern: XRCHapticPattern) async throws(XRCError) -> XRCHapticPlayback {
        guard let remote else { throw .notConnected }
        let link = try remote.commandLink()
        guard let rendering = Self.rendering(of: pattern, for: link.capabilities) else {
            let first = pattern.renderings.first?.requirements ?? [.vibration]
            throw .unsupported(first.first { !link.capabilities.supports($0) } ?? .vibration)
        }
        guard !isBusy else { throw .busy }
        if Task.isCancelled { throw .cancelled }
        let silent = link.capabilities.supports(.vibrationPauses)
        let writes = try Self.writes(for: rendering, allowsSilentSteps: silent)
        let token = reserve()
        defer { release(token) }
        for (index, write) in writes.enumerated() {
            if index > 0 {
                guard remote.epoch == link.epoch else { throw .notConnected }
                if remote.isInMaintenance { throw .busy }
                if Task.isCancelled { throw .cancelled }
            }
            // Only a report that arrives during the write that starts the playback can be its own.
            if index == writes.count - 1 { earlyReports = 0 }
            try await send(write.data, to: write.attribute, on: link.id)
        }
        guard remote.epoch == link.epoch else { throw .notConnected }
        let version: XRCHapticPlayback.Version
        if case .effects = rendering { version = .effects } else { version = .vibrationSteps }
        return start(pattern: pattern, version: version,
                     expected: Self.expectedDuration(of: rendering, finalPulse: silent ? nil : .milliseconds(20)),
                     unknownEffects: Self.unknownEffects(in: rendering), epoch: link.epoch, isComplete: true)
    }

    /// Waits until the playback in progress ends, and returns it with its ``XRCHapticPlayback/end``.
    /// Returns `nil` at once if nothing is playing.
    /// - Throws: ``XRCError/cancelled`` if the calling task is cancelled; the playback goes on.
    @discardableResult
    public func waitUntilFinished() async throws(XRCError) -> XRCHapticPlayback? {
        guard let playing = current else { return nil }
        let id = UUID()
        let result: Result<XRCHapticPlayback?, XRCError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: .failure(.cancelled))
                } else if current?.id != playing.id {
                    continuation.resume(returning: .success(lastPlayback))
                } else {
                    finishWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishWaiters.removeValue(forKey: id)?.resume(returning: .failure(.cancelled)) }
        }
        return try result.get()
    }

    // MARK: Engine side

    /// A playback is in progress or a command is being sent.
    var isBusy: Bool { reservation != nil || current != nil }

    func reserve() -> UUID {
        let token = UUID()
        reservation = token
        earlyReports = 0
        return token
    }

    /// Reserves the haptics for ``XRCRemote/identify()``.
    func reserveForIdentification() throws(XRCError) -> UUID {
        guard !isBusy else { throw .busy }
        return reserve()
    }

    /// A haptic write is sent and not answered yet.
    var isSending: Bool { writesInFlight > 0 }

    /// Writes a haptic command, counted while it waits for the remote's answer: a maintenance session that
    /// opens meanwhile waits for it (``waitUntilSent()``), since a write already sent can't be withdrawn.
    func send(_ data: Data, to attribute: UUID, on id: UUID) async throws(XRCError) {
        guard let remote else { throw .notConnected }
        writesInFlight += 1
        defer {
            writesInFlight -= 1
            if writesInFlight == 0 {
                let waiters = sentWaiters
                sentWaiters = [:]
                for waiter in waiters.values { waiter.resume() }
            }
        }
        try await remote.backend.central.write(data, to: attribute, on: id)
    }

    /// Returns when no haptic write is waiting for its answer, or when the task is cancelled. Bounded: every
    /// write completes, fails or times out within Core Bluetooth's operation timeout.
    func waitUntilSent() async {
        guard isSending else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || !isSending {
                    continuation.resume()
                } else {
                    sentWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.sentWaiters.removeValue(forKey: id)?.resume() }
        }
    }

    /// The command of `token` was sent, completely or not.
    func release(_ token: UUID) {
        guard reservation == token else { return }
        reservation = nil
        earlyReports = 0
        if var state = active, !state.isComplete {
            state.isComplete = true
            active = state
            if state.reportsEnd, state.received >= state.sent {
                finish(.reported)
            } else {
                schedule(at: state.reportsEnd ? state.deadline : state.estimatedEnd)
            }
        }
        if !isBusy { resumeIdleWaiters() }
    }

    /// One pulse of ``XRCRemote/identify()`` was accepted.
    func identificationPulseAccepted(pulse: Duration, expected: XRCHapticDuration, epoch: Int) {
        let tail = capabilities.finalPulse ?? .zero
        guard var state = active else {
            _ = start(pattern: nil, version: .vibrationSteps, expected: expected, unknownEffects: 0, epoch: epoch,
                      isComplete: false, firstCommand: pulse + tail)
            return
        }
        let now = clock.now
        state.sent += state.reportsEnd ? 1 : 0
        state.estimatedEnd = now + pulse + tail
        state.deadline = now + pulse + tail + endMargin
        active = state
        current?.deadline = state.deadline
    }

    /// A Play Haptic notification: `0` reports the end of a playback (firmware 2.1.x and protocol 2.2).
    func endReported(_ value: Data) {
        guard value.first == 0 else { return }
        if staleReports > 0 {
            // Firmware 2.1.x handles commands one at a time: a late report arrives before the playback in
            // progress could have ended. After that, the report is the current playback's.
            let now = clock.now
            let tooEarlyForCurrent = current.map { now < $0.startedAt + $0.expectedDuration.minimum } ?? true
            if let expiry = staleReportsExpiry, now < expiry, tooEarlyForCurrent {
                staleReports -= 1
                return
            }
            staleReports = 0
            staleReportsExpiry = nil
        }
        guard var state = active else {
            if reservation != nil { earlyReports += 1 }
            return
        }
        guard state.reportsEnd else { return }
        state.received += 1
        active = state
        if state.isComplete, state.received >= state.sent { finish(.reported) }
    }

    /// A maintenance session made the remote vibrate (Free Haptic, or Play Haptic after a sequence): its end
    /// report, if the remote sends one, must not end the next playback.
    func maintenanceVibrationSent(_ data: Data, to attribute: UUID, sequence: Data?) {
        guard remote?.device?.reportsPlaybackEnd == true else { return }
        let duration: Duration
        if attribute == GATT.freeHaptic {
            duration = .milliseconds(FreeHapticCodec.decode(data).reduce(FreeHapticCodec.finalPulse) { $0 + $1.milliseconds })
        } else {
            let steps = sequence.flatMap(HapticSequenceCodec.decode) ?? []
            duration = steps.reduce(Duration.zero) { $0 + ($1.duration ?? unknownEffectAllowance) }
        }
        staleReports += 1
        let expiry = clock.now + duration + endMargin
        staleReportsExpiry = max(staleReportsExpiry ?? expiry, expiry)
    }

    /// The connection ended: the playback in progress ends on XRCKit's side; the remote may finish it.
    func connectionEnded() {
        if current != nil { finish(.connectionEnded) }
        active = nil
        staleReports = 0
        staleReportsExpiry = nil
    }

    /// Returns when no playback is in progress and no command is being sent, or when the task is cancelled.
    func waitUntilIdle() async {
        guard isBusy else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled || !isBusy {
                    continuation.resume()
                } else {
                    idleWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.idleWaiters.removeValue(forKey: id)?.resume() }
        }
    }

    // MARK: Private

    private var clock: any EventClock { remote?.backend.clock ?? SystemEventClock() }

    private func start(pattern: XRCHapticPattern?, version: XRCHapticPlayback.Version, expected: XRCHapticDuration,
                       unknownEffects: Int, epoch: Int, isComplete: Bool, firstCommand: Duration? = nil) -> XRCHapticPlayback {
        let now = clock.now
        let reportsEnd = remote?.device?.reportsPlaybackEnd == true
        let span = firstCommand ?? expected.minimum
        let allowance = unknownEffectAllowance * unknownEffects
        let deadline = now + span + allowance + endMargin
        // Without end reports, a playback ends at its expected end, or at the time limit if it isn't known.
        let estimatedEnd = unknownEffects == 0 ? now + span : deadline
        var state = Active(epoch: epoch, reportsEnd: reportsEnd, isComplete: isComplete, estimatedEnd: estimatedEnd,
                           deadline: deadline)
        if reportsEnd {
            state.sent = 1
            state.received = earlyReports
        }
        earlyReports = 0
        let playback = XRCHapticPlayback(id: UUID(), pattern: pattern, version: version, expectedDuration: expected,
                                         startedAt: now, deadline: deadline)
        current = playback
        active = state
        if isComplete, reportsEnd, state.received >= state.sent {
            finish(.reported)
        } else {
            schedule(at: reportsEnd ? deadline : estimatedEnd)
        }
        return playback
    }

    private func schedule(at instant: ContinuousClock.Instant) {
        timer?.cancel()
        guard let id = current?.id else { return }
        let clock = clock
        timer = Task { [weak self] in
            do { try await clock.sleep(until: instant) } catch { return }
            // Replaced by a later time limit while waking up.
            guard !Task.isCancelled else { return }
            self?.timerFired(id)
        }
    }

    private func timerFired(_ id: UUID) {
        guard current?.id == id, let state = active, state.isComplete else { return }
        finish(state.reportsEnd ? .notReported : .estimated)
    }

    private func finish(_ end: XRCHapticPlayback.End) {
        guard var playback = current else { return }
        if end == .notReported, let state = active, state.sent > state.received {
            staleReports += state.sent - state.received
            staleReportsExpiry = clock.now + (playback.deadline - playback.startedAt)
        }
        timer?.cancel()
        timer = nil
        active = nil
        playback.end = end
        playback.endedAt = clock.now
        current = nil
        lastPlayback = playback
        if end == .notReported {
            remote?.logHaptics("the end of a haptic playback wasn't reported before the time limit; the remote may still be vibrating")
        }
        let waiters = finishWaiters
        finishWaiters = [:]
        for waiter in waiters.values { waiter.resume(returning: .success(playback)) }
        if !isBusy { resumeIdleWaiters() }
    }

    private func resumeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters = [:]
        for waiter in waiters.values { waiter.resume() }
    }

    // MARK: Patterns

    struct Write {
        let attribute: UUID
        let data: Data
    }

    /// The first version of `pattern` a remote with `capabilities` can play.
    static func rendering(of pattern: XRCHapticPattern, for capabilities: XRCCapabilities) -> XRCHapticPattern.Rendering? {
        pattern.renderings.first { $0.requirements.allSatisfy(capabilities.supports) }
    }

    /// The writes of a version, checked again whatever built it: the pattern's rules, then the bytes.
    static func writes(for rendering: XRCHapticPattern.Rendering, allowsSilentSteps: Bool) throws(XRCError) -> [Write] {
        switch rendering {
        case .vibration(let steps):
            try XRCHapticPattern.check(steps)
            let bytes = steps.flatMap { FreeHapticCodec.bytes(level: $0.level, milliseconds: $0.duration.wholeMilliseconds) }
            let data = Data(bytes)
            try FreeHapticCodec.check(data, allowsSilentSteps: allowsSilentSteps)
            return [Write(attribute: GATT.freeHaptic, data: data)]
        case .effects(let steps):
            try XRCHapticPattern.check(steps)
            let data = HapticSequenceCodec.encode(steps)
            try HapticSequenceCodec.check(data)
            // Always the sequence, then Play: never a sequence left on the remote by an earlier write.
            return [Write(attribute: GATT.hapticSequence, data: data), Write(attribute: GATT.playHaptic, data: Data([0x01]))]
        }
    }

    static func expectedDuration(of rendering: XRCHapticPattern.Rendering, finalPulse: Duration?) -> XRCHapticDuration {
        let duration = XRCHapticPattern.duration(of: rendering)
        if case .vibration = rendering, let finalPulse { return duration.adding(finalPulse) }
        return duration
    }

    static func unknownEffects(in rendering: XRCHapticPattern.Rendering) -> Int {
        guard case .effects(let steps) = rendering else { return 0 }
        return steps.filter { $0.duration == nil }.count
    }
}

/// What a remote's haptics can do.
public struct XRCHapticCapabilities: Hashable, Sendable {
    /// Vibrations and vibration patterns (``XRCFeature/vibration``).
    public let vibrations: Bool
    /// Effects of the haptic chip's library, and the silent waits between them (``XRCFeature/hapticEffects``):
    /// firmware 2.1.x included.
    public let effects: Bool
    /// Silent pauses between the steps of vibration patterns (``XRCFeature/vibrationPauses``). False on
    /// firmware 2.1.x, whose lowest vibration level still vibrates. Waits between library effects don't
    /// depend on it: see ``effects``.
    public let silentPauses: Bool
    /// The remote reports the end of each playback; otherwise XRCKit estimates it.
    public let reportsPlaybackEnd: Bool
    /// The weak step the remote adds after each vibration pattern: 20 ms on firmware without silent pauses
    /// (2.1.x), `nil` when it ends silently.
    public let finalPulse: Duration?

    /// No haptics.
    public static let none = XRCHapticCapabilities(nil)

    init(_ device: XRCDeviceInfo?) {
        let features = device?.capabilities ?? .none
        vibrations = features.supports(.vibration)
        effects = features.supports(.hapticEffects)
        silentPauses = features.supports(.vibrationPauses)
        reportsPlaybackEnd = device?.reportsPlaybackEnd ?? false
        finalPulse = vibrations && !silentPauses ? .milliseconds(20) : nil
    }
}

/// One playback: what was played, when, and how it ended.
public struct XRCHapticPlayback: Hashable, Sendable, Identifiable {
    /// The version of the pattern the remote played.
    @nonexhaustive
    public enum Version: Hashable, Sendable, CustomStringConvertible {
        /// Vibration steps (Free Haptic).
        case vibrationSteps
        /// Library effects (the haptic chip's sequencer).
        case effects

        public var description: String {
            switch self {
            case .vibrationSteps: "vibration steps"
            case .effects: "library effects"
            }
        }
    }

    /// How a playback ended, as far as XRCKit knows. Only ``reported`` comes from the remote.
    @nonexhaustive
    public enum End: Hashable, Sendable, CustomStringConvertible {
        /// The remote reported the end.
        case reported
        /// The remote doesn't report ends: XRCKit assumed it after the expected duration, or after the time
        /// limit when that isn't known.
        case estimated
        /// The remote reports ends, but none came before the ``XRCHapticPlayback/deadline``. XRCKit stopped
        /// waiting; the remote may still be vibrating, and on firmware 2.1.x it handles nothing else until it
        /// finishes. Never a proof that the motor stopped.
        case notReported
        /// The connection ended first. The remote may finish the playback on its own.
        case connectionEnded

        public var description: String {
            switch self {
            case .reported: "reported by the remote"
            case .estimated: "estimated"
            case .notReported: "not reported in time"
            case .connectionEnded: "connection ended"
            }
        }
    }

    public let id: UUID
    /// The pattern played; `nil` for ``XRCRemote/identify()``.
    public let pattern: XRCHapticPattern?
    public let version: Version
    /// How long the remote should play it, final pulse included.
    public let expectedDuration: XRCHapticDuration
    /// When the remote accepted it, on the clock of ``XRCEvent/receivedAt``: when its answer reached the
    /// iPhone, shortly after the remote started playing.
    public let startedAt: ContinuousClock.Instant
    /// When XRCKit stops waiting for the end report: the expected duration, an allowance for each effect of
    /// unknown length, and a margin. An iPhone-side limit, never a guarantee about the motor.
    public internal(set) var deadline: ContinuousClock.Instant
    /// How it ended; `nil` while in progress.
    public internal(set) var end: End?
    /// When it ended, as XRCKit saw it: when the end report reached the iPhone, or the estimated end or time
    /// limit. `endedAt - startedAt` is timed on the iPhone between Bluetooth messages, not on the motor: it can
    /// differ from ``expectedDuration`` by a few tens of milliseconds.
    public internal(set) var endedAt: ContinuousClock.Instant?
}
