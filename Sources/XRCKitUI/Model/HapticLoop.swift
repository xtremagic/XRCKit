#if os(iOS)
import Foundation
import Observation
import XRCKit

/// The Haptics tab's Loop: repeats the next play the user asks for, ``interval`` after the end of each
/// playback, until ``stop(reason:)``.
///
/// One loop and one play at a time. A repetition starts only once XRCKit has ended the previous playback,
/// reported by the remote or estimated from its expected length when the remote doesn't report ends, so the
/// loop never meets XRCKit's `busy` and never overlaps a vibration. ``interval`` is a rest between the end of
/// one playback and the start of the next, not a cycle: a 640 ms vibration with a 20 ms end pulse and a 2 s
/// interval repeats about every 2.66 s, plus Bluetooth delays.
///
/// The loop never plays on its own initiative: it is started by a play the user asked for, and each
/// repetition goes through the dashboard's single haptics path, which logs it and refuses it during an
/// exclusive operation. It stops for good at ``stop(reason:)`` (the Stop button, Loop turned off, another
/// play, the Haptics tab left, the background, a disconnection…), at a refused or failed play, and when an
/// end isn't reported in time (the remote may still be vibrating). Nothing restarts it but a new play.
/// Nothing is kept between launches: Loop is off at each launch; ``interval`` lasts as long as the model.
///
/// No firmware can interrupt a vibration once accepted: ``stop(reason:)`` cancels what hasn't started, and
/// a vibration already playing finishes on the remote (``isFinishingLastPlay``).
@MainActor
@Observable
final class HapticLoop {
    enum Phase: Equatable {
        case idle
        /// Started by a play asked during another loop: waits for the end of that loop's playback.
        case waitingForCurrentEnd
        /// Sending a play, or the remote playing it.
        case playing
        /// Resting between the end of a playback and the next play.
        case resting(until: ContinuousClock.Instant)
    }

    /// How the latest loop ended.
    struct Stop: Equatable {
        let subject: String
        let reason: String
        let plays: Int
    }

    /// What one play of the loop gave.
    enum PlayOutcome {
        case accepted(XRCHapticPlayback)
        /// Refused or failed, with the reason; the play path has already logged and shown it.
        case refused(String)
    }

    /// The intervals offered. 200 ms keeps a gap the hand can feel; 10 s is plenty to rehearse a signal.
    static let intervals: [Duration] = [
        .milliseconds(200), .milliseconds(500), .seconds(1), .milliseconds(1500), .seconds(2), .seconds(3),
        .seconds(5), .seconds(10),
    ]
    static let defaultInterval: Duration = .seconds(2)

    /// The user's switch: the next play repeats. Off at each launch. Turning it off stops a running loop.
    var isEnabled = false {
        didSet { if oldValue, !isEnabled { stop(reason: "Loop turned off") } }
    }
    /// The rest between the end of a playback and the next play. A change applies at once, also to a rest
    /// in progress, which ends `interval` after its start.
    var interval: Duration = HapticLoop.defaultInterval {
        didSet { if interval != oldValue { restSleeper?.cancel() } }
    }
    private(set) var phase: Phase = .idle
    /// What repeats, for the status and the log.
    private(set) var subject: String?
    /// Plays the remote accepted in the current loop, or in the latest one.
    private(set) var count = 0
    /// The number of the play being sent or played.
    private(set) var currentPlay = 0
    private(set) var lastStop: Stop?
    /// The latest playback the loop started: after a stop it may still be playing on the remote.
    private(set) var lastPlaybackID: UUID?

    var isRunning: Bool { phase != .idle }

    /// Times the rests. Tests pass the simulator's virtual clock.
    @ObservationIgnored var clock: any EventClock = SystemEventClock()
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The current rest's sleep: cancelled when ``interval`` changes, to start again with the new value.
    @ObservationIgnored private var restSleeper: Task<Void, any Error>?
    /// Changes at every start and stop: work of an older loop recognizes it and does nothing more.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var log: (@MainActor (String, [String]) -> Void)?

    /// Whether `playback` is the loop's own and still playing after the loop stopped.
    func isFinishingLastPlay(_ current: XRCHapticPlayback?) -> Bool {
        !isRunning && current != nil && current?.id == lastPlaybackID
    }

    /// Starts a loop, replacing any other: plays at once, or, with `afterCurrentEnd`, once the playback in
    /// progress has ended. `play` plays once through the dashboard's haptics path, with the play's number.
    func start(subject: String, afterCurrentEnd: Bool, haptics: XRCHaptics,
               log: @escaping @MainActor (String, [String]) -> Void,
               play: @escaping @MainActor (Int) async -> PlayOutcome) {
        stop(reason: "Another play requested")
        generation &+= 1
        let generation = generation
        self.subject = subject
        self.log = log
        count = 0
        currentPlay = 0
        lastStop = nil
        lastPlaybackID = nil
        phase = afterCurrentEnd ? .waitingForCurrentEnd : .playing
        var details = [subject, "interval \(interval.loopTitle)"]
        if afterCurrentEnd { details.append("starts when the current playback ends") }
        log("Loop started", details)
        task = Task { [weak self] in
            await self?.run(generation: generation, afterCurrentEnd: afterCurrentEnd, haptics: haptics, play: play)
        }
    }

    /// Ends the loop: no further play. A play being sent is cancelled if the remote hasn't accepted it yet; a
    /// vibration already playing finishes on the remote. Does nothing if no loop runs, so it can be called
    /// at every change of the dashboard's activity.
    func stop(reason: String) {
        generation &+= 1
        task?.cancel()
        task = nil
        restSleeper?.cancel()
        restSleeper = nil
        guard phase != .idle else { return }
        phase = .idle
        let subject = subject ?? "Haptics"
        lastStop = Stop(subject: subject, reason: reason, plays: count)
        log?("Loop stopped", [subject, reason, count == 1 ? "1 play" : "\(count) plays"])
    }

    // MARK: Private

    private func isCurrent(_ generation: Int) -> Bool {
        generation == self.generation && !Task.isCancelled
    }

    private func run(generation: Int, afterCurrentEnd: Bool, haptics: XRCHaptics,
                     play: @MainActor (Int) async -> PlayOutcome) async {
        if afterCurrentEnd {
            let previous: XRCHapticPlayback?
            // Throws only when cancelled, that is stopped.
            do { previous = try await haptics.waitUntilFinished() } catch { return }
            guard isCurrent(generation) else { return }
            if previous?.end == .notReported {
                stop(reason: "The previous playback's end wasn't reported: the remote may still be vibrating")
                return
            }
        }
        while isCurrent(generation) {
            phase = .playing
            currentPlay = count + 1
            let outcome = await play(currentPlay)
            guard generation == self.generation else {
                // Stopped while the play was being sent: if the remote accepted it, it plays once, no more.
                if case .accepted(let playback) = outcome { lastPlaybackID = playback.id }
                return
            }
            guard case .accepted(let playback) = outcome else {
                if case .refused(let reason) = outcome { stop(reason: reason) }
                return
            }
            count += 1
            lastPlaybackID = playback.id
            guard let end = await end(of: playback, haptics: haptics) else {
                // Cancelled, or another play took over the remote: the loop can't time its next play.
                if isCurrent(generation) { stop(reason: "The playback's end is unknown") }
                return
            }
            guard isCurrent(generation) else { return }
            switch end {
            case .reported, .estimated:
                break
            case .notReported:
                stop(reason: "End not reported in time: the remote may still be vibrating")
                return
            case .connectionEnded:
                stop(reason: "Connection ended")
                return
            }
            guard await rest(generation: generation) else { return }
        }
    }

    /// Waits for the end of `playback`, as XRCKit reports it; nil if cancelled.
    private func end(of playback: XRCHapticPlayback, haptics: XRCHaptics) async -> XRCHapticPlayback.End? {
        if haptics.current?.id == playback.id {
            guard let ended = try? await haptics.waitUntilFinished() else { return nil }
            return ended.id == playback.id ? ended.end : nil
        }
        // Already ended (a remote that reports at once): XRCKit kept it as the last playback.
        guard let last = haptics.lastPlayback, last.id == playback.id else { return nil }
        return last.end
    }

    /// Rests ``interval`` from now, following its changes; false if the loop stopped meanwhile.
    private func rest(generation: Int) async -> Bool {
        let start = clock.now
        while isCurrent(generation) {
            let deadline = start + interval
            guard clock.now < deadline else { return true }
            phase = .resting(until: deadline)
            let clock = clock
            let sleeper = Task { try await clock.sleep(until: deadline) }
            restSleeper = sleeper
            let result = await withTaskCancellationHandler {
                await sleeper.result
            } onCancel: {
                sleeper.cancel()
            }
            if restSleeper == sleeper { restSleeper = nil }
            // Woken by the clock: rested. Cancelled: stopped, or the interval changed (the loop goes on).
            if case .success = result { return isCurrent(generation) }
        }
        return false
    }
}

extension Duration {
    /// An interval of the Loop: "200 ms", "1.5 s", "2 s".
    var loopTitle: String {
        let milliseconds = milliseconds
        if milliseconds < 1000 { return "\(milliseconds) ms" }
        let seconds = Double(milliseconds) / 1000
        return seconds.formatted(.number.precision(.fractionLength(0...1))) + " s"
    }
}
#endif
