import Foundation
import Observation
import XRCKit

/// The demo's state: one ``XRCRemote``, counters and the log. Everything Bluetooth goes through
/// XRCKit's public API.
@MainActor
@Observable
final class DemoModel {
    let remote: XRCRemote
    let log: EventLog
    /// The Motion tab's streams and charts.
    let motion: MotionMonitor
    #if DEBUG
    /// EXPERIMENTAL: the Rotation Lab and its Motion Recorder (Debug builds only).
    let rotationLab: RotationLab
    let calibration: CalibrationSession
    #endif
    /// The Haptics tab's pattern editor.
    let hapticEditor = HapticEditor()
    /// The Screen tab's image and its settings.
    let screenImageEditor = ScreenImageEditor()

    /// Events received per kind, since launch or the last reset.
    private(set) var counts: [XRCEvent.Kind: Int] = [:]
    private(set) var totalEvents = 0
    /// Changes at every event of a kind: lets views animate each event.
    private(set) var pulses: [XRCEvent.Kind: Int] = [:]

    /// How the event stream delivers taps. Changing it starts a new stream.
    var tapMode: XRCTapMode = .exclusive {
        didSet {
            guard tapMode != oldValue else { return }
            log.append(.app, "Tap mode: \(tapMode.title)", details: [tapMode.summary])
            startEvents()
        }
    }

    /// The text typed for the remote's screen.
    var screenDraft = "" {
        didSet {
            guard screenDraft != oldValue, liveScreenUpdates, draftScreenText != nil, canShowText else { return }
            Task { await showDraft() }
        }
    }
    /// Converts accents and typographic punctuation to ASCII (`XRCScreenText(converting:)`). Off by default:
    /// XRCKit never alters a text unless asked.
    var convertsScreenDraft = false {
        didSet {
            guard convertsScreenDraft != oldValue, liveScreenUpdates, draftScreenText != nil, canShowText else { return }
            Task { await showDraft() }
        }
    }
    /// Sends the draft at every change, and once when turned on.
    var liveScreenUpdates = false {
        didSet {
            guard liveScreenUpdates, !oldValue, draftScreenText != nil, canShowText else { return }
            Task { await showDraft() }
        }
    }
    /// The last text or image XRCDemo asked the remote to show.
    private(set) var requestedScreenContent: XRCScreenContent?

    var vibrationStrength: XRCVibration.Strength = .medium
    /// Milliseconds, a multiple of 20.
    var vibrationDuration: Double = 200
    private(set) var isSelecting = false
    private(set) var isIdentifying = false
    /// The last command error, shown until the next command.
    private(set) var commandError: String?
    /// The last haptic command error, shown on the Haptics tab until the next haptic command.
    private(set) var hapticError: String?

    /// Why the remembered remote isn't being connected, when XRCDemo knows: shown with the Disconnected state.
    private(set) var idleReason: IdleReason?
    /// Whether this remote was created with `connectsAutomatically` (the Auto Connect setting).
    let connectsAutomatically: Bool

    enum IdleReason: Equatable {
        /// The user tapped Disconnect, now or in an earlier launch: remembered by XRCKit.
        case disconnectedByUser
        /// Auto Connect is off: nothing until Connect.
        case autoConnectOff
        /// XRCDemo let go of the remote while in the background (`pause()`): not remembered.
        case pausedInBackground
    }

    @ObservationIgnored private var observed = ObservedState()
    @ObservationIgnored private var loggedPlayback: UUID?
    @ObservationIgnored private var eventsTask: Task<Void, Never>?

    /// Whether ``remote`` is a physical remote or a virtual one.
    let mode: RemoteMode

    /// `connectsAutomatically` must be the value `remote` was created with.
    init(remote: XRCRemote = XRCRemote(), mode: RemoteMode = .physical, connectsAutomatically: Bool = true,
         log: EventLog = EventLog()) {
        self.remote = remote
        self.mode = mode
        self.connectsAutomatically = connectsAutomatically
        self.log = log
        self.motion = MotionMonitor(remote: remote, log: log)
        #if DEBUG
        // One set of recordings per mode: virtual readings never mix with a real remote's.
        rotationLab = RotationLab(remote: remote, log: log, store: MotionRecordingStore(
            url: URL.applicationSupportDirectory.appending(path: "MotionRecordings-\(mode.rawValue).json")))
        calibration = CalibrationSession(remote: remote, log: log, kind: mode == .physical ? .physical : .virtual)
        #endif
        observed = ObservedState(remote)
        if let selection = remote.selection {
            // With a remembered remote, XRCKit is already connecting unless the user disconnected it.
            let detail: String
            if remote.connectionState != .idle {
                detail = "Connecting automatically"
            } else if connectsAutomatically {
                idleReason = .disconnectedByUser
                detail = "Disconnected at your request: not connected until you tap Connect"
            } else {
                idleReason = .autoConnectOff
                detail = "Auto Connect is off: not connected until you tap Connect"
            }
            log.append(.app, "XRCDemo started", details: ["Remembered remote: \(selection.name)", detail])
        } else {
            log.append(.app, "XRCDemo started", details: ["No remote chosen"])
        }
        trackState()
        trackPlayback()
        startEvents()
    }

    /// Ends what this model started before it is replaced: the event stream, the sensors, the connection.
    /// The connection is paused, not disconnected: switching modes isn't a request to disconnect, so the
    /// remote is connected again automatically when the mode comes back or at the next launch.
    func close() {
        eventsTask?.cancel()
        eventsTask = nil
        motion.isAccelerometerOn = false
        motion.isGyroscopeOn = false
        #if DEBUG
        rotationLab.isRunning = false
        calibration.leave()
        #endif
        remote.pause()
    }

    /// The app went to the background: XRCDemo can't use the remote there (no background mode), so it lets
    /// go of it, without remembering it, so that the remote can sleep or serve another app or iPhone.
    func enteredBackground(releasesRemote: Bool) {
        guard releasesRemote, remote.connectionState.isActive else { return }
        remote.pause()
        idleReason = .pausedInBackground
        log.append(.connection, "Released while in the background", details: ["pause(): not remembered as a disconnection"])
    }

    /// The app is active again: reconnect what ``enteredBackground(releasesRemote:)`` released.
    func becameActive() {
        guard idleReason == .pausedInBackground else { return }
        idleReason = nil
        log.append(.connection, "Back in the foreground", details: ["resume()"])
        remote.resume()
    }

    /// One stream at a time, in the chosen tap mode. maximumAge nil: this test app shows every event,
    /// with the delay it reached the app.
    private func startEvents() {
        eventsTask?.cancel()
        let mode = tapMode
        eventsTask = Task { [weak self, remote] in
            for await event in remote.events(maximumAge: nil, taps: mode) {
                self?.received(event, mode: mode)
            }
        }
    }

    // MARK: Connection

    func chooseRemote() async {
        guard !isSelecting else { return }
        isSelecting = true
        defer { isSelecting = false }
        commandError = nil
        do throws(XRCError) {
            let identity = try await remote.select()
            idleReason = nil
            log.append(.connection, "Remote chosen", details: [identity.name])
        } catch .selectionCancelled {
            log.append(.connection, "Remote choice cancelled")
        } catch {
            fail("Choosing a remote failed", error)
        }
    }

    func connect() {
        commandError = nil
        log.append(.connection, "Connect requested")
        idleReason = nil
        remote.start()
    }

    func disconnect() {
        commandError = nil
        log.append(.connection, "Disconnect requested", details: ["Remembered: no automatic connection until Connect"])
        idleReason = .disconnectedByUser
        remote.disconnect()
    }

    func forget() {
        commandError = nil
        let name = remote.selection?.name ?? "remote"
        log.append(.connection, "Forget requested", details: [name])
        idleReason = nil
        remote.forget()
    }

    // MARK: Commands

    var vibration: XRCVibration? {
        try? XRCVibration(strength: vibrationStrength, duration: .milliseconds(Int(vibrationDuration)))
    }

    func vibrate() async {
        guard let vibration else { return }
        await play(XRCHapticPattern(vibration), title: "Vibration",
                   summary: "\(vibration.strength.title), \(vibration.duration.milliseconds) ms")
    }

    /// Plays one library effect.
    func play(_ effect: XRCHapticEffect) async {
        do throws(XRCError) {
            let pattern = try XRCHapticPattern(effects: [.effect(effect)], name: effect.name)
            await play(pattern, title: "Effect", summary: effect.description)
        } catch {
            failHaptics("Effect failed", error, details: [effect.description])
        }
    }

    /// Plays a predefined pattern, or the edited one.
    func play(_ pattern: XRCHapticPattern) async {
        await play(pattern, title: pattern.name ?? "Pattern", summary: nil)
    }

    /// Plays one vibration step of the pattern editor alone, to feel it.
    func preview(_ step: XRCHapticStep) async {
        do throws(XRCError) {
            await play(try XRCHapticPattern([step], name: "Step Preview"), title: "Step preview", summary: nil)
        } catch {
            failHaptics("Step preview refused", error)
        }
    }

    func playEditedPattern() async {
        do throws(XRCError) {
            await play(try hapticEditor.makePattern(), title: "Custom pattern", summary: nil)
        } catch {
            failHaptics("Custom pattern refused", error)
        }
    }

    /// One path for every haptic command, so that the log tells how each one went.
    private func play(_ pattern: XRCHapticPattern, title: String, summary: String?) async {
        hapticError = nil
        var details = summary.map { [$0] } ?? []
        do throws(XRCError) {
            let playback = try await remote.haptics.play(pattern)
            details.append("\(playback.version.title), expected \(playback.expectedDuration.title)")
            log.append(.haptics, "\(title) accepted", details: details)
        } catch {
            failHaptics("\(title) failed", error, details: details)
        }
    }

    func identify() async {
        guard !isIdentifying else { return }
        isIdentifying = true
        defer { isIdentifying = false }
        commandError = nil
        do throws(XRCError) {
            try await remote.identify()
            log.append(.command, "Identify accepted")
        } catch {
            fail("Identify failed", error)
        }
    }

    // MARK: Screen

    /// The draft as a screen text, or nil if the remote can't draw it (see ``draftProblem``).
    var draftScreenText: XRCScreenText? { try? makeDraftText() }

    /// Whether the conversion changed the draft: the preview then shows the converted text.
    var draftWasConverted: Bool {
        guard convertsScreenDraft, let text = draftScreenText else { return false }
        // Compared with the strict reading, not the typed string: a suit typed with a variation selector
        // is the same text.
        guard let strict = try? XRCScreenText(screenDraft) else { return true }
        return strict != text
    }

    private func makeDraftText() throws(XRCError) -> XRCScreenText {
        convertsScreenDraft ? try XRCScreenText(converting: screenDraft) : try XRCScreenText(screenDraft)
    }

    /// Why the draft can't be sent, in XRCKit's words.
    var draftProblem: String? {
        do throws(XRCError) {
            _ = try makeDraftText()
            return nil
        } catch .invalidArgument(let detail) {
            return detail.prefix(1).uppercased() + detail.dropFirst() + "."
        } catch {
            return error.description
        }
    }

    func insertSuit(_ suit: XRCCardSuit) { screenDraft.append(suit.symbol) }
    func insertLineBreak() { screenDraft.append("\n") }

    /// Connected to a remote with a screen.
    var canShowText: Bool {
        remote.connectionState == .connected && remote.screen.supportsText
    }

    /// Connected to a remote whose screen shows images.
    var canShowImage: Bool {
        remote.connectionState == .connected && remote.screen.supportsImages
    }

    /// Sends the edited image, on request only: changing a setting never sends anything.
    func sendImage() async {
        guard screenImageEditor.isReadyToSend, let image = screenImageEditor.image else { return }
        commandError = nil
        requestedScreenContent = .image(image)
        let started = ContinuousClock.now
        let summary = [screenImageEditor.title, image.logDescription]
        do throws(XRCError) {
            try await remote.screen.show(image)
            let elapsed = (ContinuousClock.now - started).milliseconds
            log.append(.command, "Image accepted", details: summary + ["all 1024 bytes acknowledged after \(elapsed) ms"])
        } catch .superseded {
            log.append(.command, "Image superseded", details: summary + ["a newer request replaced it before it was sent"])
        } catch {
            fail("Image failed", error, details: summary)
        }
    }

    func showDraft() async {
        guard let text = draftScreenText else { return }
        await show(text)
    }

    func clearScreen() async {
        await show(.blank)
    }

    /// One path for every text, so that the log tells how each request ended.
    private func show(_ text: XRCScreenText) async {
        commandError = nil
        requestedScreenContent = .text(text)
        let started = ContinuousClock.now
        let summary = [text.logDescription, "\(text.byteCount) bytes"]
        do throws(XRCError) {
            try await remote.screen.show(text)
            let elapsed = (ContinuousClock.now - started).milliseconds
            log.append(.command, text.isBlank ? "Screen cleared" : "Text accepted",
                       details: summary + ["accepted after \(elapsed) ms"])
        } catch .superseded {
            log.append(.command, "Text superseded", details: summary + ["a newer text replaced it before it was sent"])
        } catch {
            fail(text.isBlank ? "Clearing the screen failed" : "Text failed", error, details: summary)
        }
    }

    func resetCounters() {
        counts = [:]
        totalEvents = 0
    }

    // MARK: App

    func sceneBecame(_ phase: String) {
        log.append(.app, "App \(phase)")
    }

    /// Facts for the head of a copied log.
    func reportHeader() -> [String] {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var lines = ["XRCDemo \(version) (\(build)) · iOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(Self.hardwareModel)"]
        if let selection = remote.selection {
            var remoteLine = "Remote: \(selection.name) · \(remote.connectionState.title)"
            if let device = remote.device {
                remoteLine += " · firmware \(device.firmwareVersion ?? "not reported") (\(device.support.title))"
            }
            lines.append(remoteLine)
        } else {
            lines.append("Remote: none")
        }
        lines.append("Exported \(Date.now.formatted(.iso8601))")
        return lines
    }

    // MARK: Private

    private func received(_ event: XRCEvent, mode: XRCTapMode) {
        let now = ContinuousClock.now
        let nowDate = Date.now
        counts[event.kind, default: 0] += 1
        pulses[event.kind, default: 0] += 1
        totalEvents += 1

        var details: [String] = []
        if let sequence = event.sequence {
            var text = "#\(sequence.number)"
            if sequence.missedBefore > 0 { text += ", \(sequence.missedBefore) missed before" }
            details.append(text)
        }
        if let time = event.occurredAt {
            let physical = time.estimate.date(now: now, nowDate: nowDate)
            details.append("physical \(EventLog.time(physical)) ± \(time.uncertainty.milliseconds) ms")
        }
        let delay = now - event.receivedAt
        if event.kind == .tap || event.kind == .doubleTap {
            // Shown for every tap, to compare the modes: an exclusive tap waits for its window.
            details.append("\(mode.title): delivered \(delay.milliseconds) ms after reception")
        } else if delay >= .milliseconds(100) {
            details.append("reached the app \(delay.milliseconds) ms after reception")
        }
        log.append(.event, event.kind.title, details: details,
                   date: event.receivedAt.date(now: now, nowDate: nowDate))
    }

    private func fail(_ title: String, _ error: XRCError, details: [String] = []) {
        commandError = error.description
        log.append(.failure, title, details: details + [error.description])
    }

    private func failHaptics(_ title: String, _ error: XRCError, details: [String] = []) {
        hapticError = error.hapticExplanation
        log.append(.failure, title, details: details + [error.description])
    }

    /// Logs how each playback ended, as XRCKit knows it.
    private func trackPlayback() {
        withObservationTracking {
            _ = remote.haptics.lastPlayback
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.playbackEnded()
                self?.trackPlayback()
            }
        }
    }

    private func playbackEnded() {
        guard let playback = remote.haptics.lastPlayback, playback.id != loggedPlayback,
              let end = playback.end else { return }
        loggedPlayback = playback.id
        var details = [end.title]
        if let endedAt = playback.endedAt {
            details.append("after \((endedAt - playback.startedAt).milliseconds) ms (iPhone side, expected \(playback.expectedDuration.title))")
        }
        let name = playback.pattern == nil ? "Identify" : (playback.pattern?.name ?? "Pattern")
        log.append(end == .notReported ? .failure : .haptics, "\(name) ended", details: details)
    }

    /// Logs changes of availability, connection and device information.
    private func trackState() {
        withObservationTracking {
            _ = remote.availability
            _ = remote.connectionState
            _ = remote.device
            _ = remote.selection
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.stateChanged()
                self?.trackState()
            }
        }
    }

    private func stateChanged() {
        let new = ObservedState(remote)
        let old = observed
        observed = new
        if new.availability != old.availability {
            log.append(.bluetooth, "Bluetooth \(new.availability.title.lowercased())")
        }
        if new.connectionState != old.connectionState {
            var details: [String] = []
            if old.connectionState == .connected, let last = remote.lastDisconnection {
                details.append("reason: \(last.reason.description)")
            }
            log.append(.connection, new.connectionState.title, details: details)
        }
        if new.device != old.device, let device = new.device {
            let features = device.capabilities.features.count
            log.append(.device, "Firmware \(device.firmwareVersion ?? "version not reported")",
                       details: [device.support.title, "\(features) features"])
        }
    }

    private struct ObservedState {
        var availability: XRCAvailability = .notStarted
        var connectionState: XRCConnectionState = .noSelection
        var device: XRCDeviceInfo?

        init() {}

        @MainActor
        init(_ remote: XRCRemote) {
            availability = remote.availability
            connectionState = remote.connectionState
            device = remote.device
        }
    }

    private static let hardwareModel: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }()
}
