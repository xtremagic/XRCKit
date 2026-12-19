#if os(iOS)
import Foundation
import Observation
import XRCKit

/// The state behind ``XRCDashboard``: one `XRCRemote`, the counters, the editors and the log.
/// Everything Bluetooth goes through XRCKit's public API.
///
/// Create one model per remote and keep it for as long as the dashboard shows that remote: it logs the
/// remote's state and, while the Live Events tab is shown, consumes its event stream. Call ``close()`` before
/// replacing it.
///
/// Only the tab in use does its work: a hidden tab, the app in the background or covered by the app's own
/// screen (``isCovered``) receives no test events, runs no sensor and animates nothing. The connection,
/// its log and operations already started go on; settings, selections and results are kept, and a tab
/// resumes at once when shown again.
@MainActor
@Observable
public final class XRCDashboardModel {
    /// The remote the dashboard shows and commands.
    public let remote: XRCRemote
    let log: EventLog
    /// The Motion tab's streams and charts.
    let motion: MotionMonitor
    /// The Haptics tab's pattern editor.
    let hapticEditor = HapticEditor()
    /// The Haptics tab's Loop: repeats the next play until stopped. Off at each launch.
    let hapticLoop = HapticLoop()
    /// The Screen tab's image and its settings.
    let screenImageEditor = ScreenImageEditor()
    /// The Screen tab's drawing, kept between launches by apps (``init(remote:settings:continuing:)``).
    let screenDrawing: ScreenDrawingEditor
    /// Sends the drawing: Send Drawing, and Auto Send while it is on.
    let autoSend: AutoSendSender

    /// Events received per kind, since launch or the last reset.
    private(set) var counts: [XRCEvent.Kind: Int] = [:]
    private(set) var totalEvents = 0
    /// Changes at every event of a kind: lets views animate each event.
    private(set) var pulses: [XRCEvent.Kind: Int] = [:]

    /// Which tab is shown and whether the dashboard is in use: decides what runs (``activityChanged()``).
    let activity = DashboardActivity()

    /// How the Live Events tab's event stream delivers taps (its setting). Changing it starts a new stream
    /// if the tab is in use, or when it is next shown.
    public var tapMode: XRCTapMode = .exclusive {
        didSet {
            guard tapMode != oldValue, !isClosed else { return }
            record(.app, "Tap mode: \(tapMode.title)", details: [tapMode.summary])
            activityChanged()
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
    /// The last text or image the app asked the remote to show.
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

    /// Why the remembered remote isn't being connected, when the app knows: shown with the Disconnected state.
    private(set) var idleReason: IdleReason?
    /// Whether this remote was created with `connectsAutomatically` (the Auto Connect setting).
    let connectsAutomatically: Bool
    /// The Connection Settings shown in the Remote tab, if the app offers them.
    let settings: XRCDashboardSettings?

    /// An operation of the app that needs the remote to itself, described in one short sentence, or `nil`.
    ///
    /// While it is set, the dashboard sends nothing to the remote and leaves its connection as it is: Choose
    /// Remote, Connect, Disconnect, Forget, Identify, vibrations, patterns and effects, screen texts and
    /// images, and turning a sensor or turn recognition on are refused, their controls are disabled and show
    /// the sentence, and the remote isn't released in the background. Events, state and the log go on; a
    /// sensor already on stays on. Set it before the operation starts and back to `nil` when it ends,
    /// whatever its outcome: everything is available again at once.
    public var exclusiveOperation: String? {
        didSet {
            motion.exclusiveOperation = exclusiveOperation
            // What repeats or sends by itself stops for good: nothing resumes when the operation ends.
            if let operation = exclusiveOperation, operation != oldValue {
                hapticLoop.stop(reason: operation)
                autoSend.stop(reason: operation)
            }
            // Ended while the app is in the background: the remote is released as it would have been.
            if oldValue != nil, exclusiveOperation == nil, isInBackground, !isClosed {
                enteredBackground(releasesRemote: releasesInBackground)
            }
        }
    }

    /// Called only with the events the Live Events tab records, after each is counted and logged: that is,
    /// only while Live Events is the tab in use (shown, the app active, nothing covering the dashboard:
    /// ``isCovered``). Events that happen at any other time are neither recorded nor passed on, and are never
    /// delivered later. An app that needs every event opens its own stream with
    /// `remote.events(maximumAge:taps:)` instead. Capture the model weakly in it, or it is never released.
    @ObservationIgnored public var onEvent: (@MainActor (XRCEvent) -> Void)?

    enum IdleReason: Equatable {
        /// The user tapped Disconnect, now or in an earlier launch: remembered by XRCKit.
        case disconnectedByUser
        /// Auto Connect is off: nothing until Connect.
        case autoConnectOff
        /// The app let go of the remote while in the background (`pause()`): not remembered.
        case pausedInBackground
    }

    @ObservationIgnored private var observed = ObservedState()
    /// Set by ``close()``: the model writes nothing more to the log and leaves the remote alone.
    @ObservationIgnored private(set) var isClosed = false
    /// The scene's last phase was the background.
    @ObservationIgnored private var isInBackground = false
    @ObservationIgnored private var loggedPlayback: UUID?
    /// The Live Events tab's event stream: open only while that tab is in use (``activityChanged()``).
    @ObservationIgnored private let events = EventsSubscription()

    /// Whether ``remote`` is a virtual remote made by XRCKitTesting rather than a physical one: the dashboard then
    /// says so, hides the Connection Settings and never releases it in the background.
    let isVirtual: Bool

    /// Creates the model of a dashboard for `remote`.
    ///
    /// - Parameters:
    ///   - remote: The remote to show, created by the app.
    ///   - settings: The Connection Settings to show in the Remote tab, or `nil` to show none.
    ///   - previous: The model this one replaces, if any: the new model continues its log. Call ``close()`` on
    ///     it first. If it showed the same remote, the remote is reconnected.
    public convenience init(remote: XRCRemote, settings: XRCDashboardSettings? = nil,
                            continuing previous: XRCDashboardModel? = nil) {
        // close() paused it: the new model takes it over.
        if previous?.remote === remote { remote.resume() }
        self.init(remote: remote, isVirtual: !remote.usesCoreBluetooth,
                  connectsAutomatically: remote.connectsAutomatically, settings: settings,
                  log: previous?.log ?? EventLog(), drawingStore: .standard)
    }

    /// `connectsAutomatically` must be the value `remote` was created with. `drawingStore` keeps the drawing
    /// between launches; `nil` (tests, previews) keeps nothing.
    init(remote: XRCRemote = XRCRemote(), isVirtual: Bool = false, connectsAutomatically: Bool = true,
         settings: XRCDashboardSettings? = nil, log: EventLog = EventLog(),
         drawingStore: ScreenDrawingStore? = nil) {
        self.remote = remote
        screenDrawing = ScreenDrawingEditor(store: drawingStore)
        autoSend = AutoSendSender(remote: remote)
        self.isVirtual = isVirtual
        self.connectsAutomatically = connectsAutomatically
        self.settings = settings
        self.log = log
        self.motion = MotionMonitor(remote: remote, log: log, clock: remote.eventClock)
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
            record(.app, "\(appName) started", details: ["Remembered remote: \(selection.name)", detail])
        } else {
            record(.app, "\(appName) started", details: ["No remote chosen"])
        }
        trackState()
        trackPlayback()
        connectScreenDrawing()
        activity.onChange = { [weak self] in self?.activityChanged() }
        motion.rotationLab.onShownChange = { [weak self] in self?.activityChanged() }
        screenDrawing.onShownChange = { [weak self] in self?.activityChanged() }
        activityChanged()
    }

    /// Ends what this model started before it is replaced: the event stream, the sensors and turn
    /// recognition, a haptic Loop, Auto Send, the connection; a drawing change not yet saved is saved.
    /// The connection is paused, not disconnected: replacing the model isn't a
    /// request to disconnect, so the remote is reconnected by a new model of the same remote
    /// (``init(remote:settings:continuing:)``) or at the next launch. While ``exclusiveOperation`` is set,
    /// the connection is left as it is.
    ///
    /// A closed model stays closed: it sends nothing more to the remote and never pauses or resumes it again
    /// (the scene's phase, ``exclusiveOperation`` and a second `close()` leave it alone). It writes nothing
    /// more to the log, which a new model may continue, except the entries the app adds with
    /// ``addLogEntry(_:details:isFailure:)``. Its observations of the remote end at their next change.
    public func close() {
        guard !isClosed else { return }
        motion.isTurnsOn = false
        motion.isAccelerometerOn = false
        motion.isGyroscopeOn = false
        motion.isClosed = true
        // Logged while the model still writes to the log.
        hapticLoop.stop(reason: "Dashboard closed")
        autoSend.stop(reason: "The dashboard closed.")
        screenDrawing.flush()
        isClosed = true
        activity.isClosed = true
        activityChanged()
        if exclusiveOperation == nil { remote.pause() }
    }

    // MARK: Activity

    /// Starts what the tab in use needs and stops what the others started, from ``activity`` and the user's
    /// settings. Called after every change of the shown tab, the scene's phase, ``isCovered``, ``close()``,
    /// the tap mode and the connection. Idempotent: it only starts or stops what differs, so a second call
    /// does nothing and quick switches never leave two streams open. It sends nothing to the remote itself:
    /// the event stream is XRCKit's local fan-out, and the motion monitor starts and stops its own streams.
    ///
    /// - Live Events: its event stream exists only while it is the active tab. Events that happen while it
    ///   isn't, and a tap still waiting for its double-tap window when it stops, are never delivered.
    /// - Motion: ``MotionMonitor/isActive``; the sensor switches stay the user's choice. While Rotation Lab's page
    ///   is shown, the lab works instead (``RotationLabModel/isActive``) and the rest of the tab is suspended.
    /// - Haptics: a running Loop stops for good as soon as Haptics isn't the tab in use (another tab, the
    ///   background, a covering screen, closing). A vibration already accepted finishes on the remote;
    ///   coming back starts nothing.
    /// - Screen: Auto Send works only while the drawing is shown on the tab in use
    ///   (``ScreenDrawingEditor/isShown``); otherwise it is off, its waiting image cancelled, and it stays off
    ///   until the user turns it on again. The drawing itself is kept; the remote's screen is left as it is.
    /// - Remote and the rest of Haptics and Screen: no work of their own to start or stop here. Their views
    ///   pause their animations while hidden; commands already started finish.
    func activityChanged() {
        let active = isClosed ? nil : activity.activeTab
        if active == .liveEvents {
            if events.task == nil || events.mode != tapMode { startEvents() }
        } else if events.task != nil {
            stopEvents()
        }
        if active != .haptics, hapticLoop.isRunning {
            hapticLoop.stop(reason: inactiveReason(loop: true))
        }
        // The reason first, for the log and the Screen tab; then the sender knows it may not send.
        let drawingInUse = active == .screen && screenDrawing.isShown
        if !drawingInUse, autoSend.isOn { autoSend.stop(reason: inactiveReason(loop: false)) }
        autoSend.setActive(drawingInUse)
        // Motion and its Rotation Lab page never work together: the one stopping goes first.
        let motionTab = active == .motion
        let lab = motion.rotationLab
        if lab.isShown {
            motion.isActive = false
            lab.setActive(motionTab)
        } else {
            lab.setActive(false)
            motion.isActive = motionTab
        }
    }

    /// Why a feature of a tab no longer runs, from ``activity``: in the Loop's words (`loop`) or as Auto
    /// Send's sentence.
    private func inactiveReason(loop: Bool) -> String {
        if isClosed || activity.isClosed { return loop ? "Dashboard closed" : "The dashboard closed." }
        if !activity.isForeground { return loop ? "App in the background" : "The app went to the background." }
        if activity.isCovered { return loop ? "Dashboard covered" : "Another screen covers the dashboard." }
        if loop { return "Haptics tab left" }
        return activity.selectedTab == .screen ? "The drawing is no longer shown." : "Screen tab left."
    }

    /// Adds an entry to the dashboard's log, for the app's own features: newest first in the Log sheet,
    /// copied and shared with the rest.
    public func addLogEntry(_ title: String, details: [String] = [], isFailure: Bool = false) {
        log.append(isFailure ? .failure : .app, title, details: details)
    }

    /// Appends the model's own entries to the log, unless the model is closed: a log another model continues
    /// gets nothing more from this one.
    private func record(_ category: LogEntry.Category, _ title: String, details: [String] = [], date: Date = .now) {
        guard !isClosed else { return }
        log.append(category, title, details: details, date: date)
    }

    /// The scene's phase changed: logged; in the background, the physical remote is released if the
    /// settings say so and nothing holds the connection; back in the foreground, it is reconnected.
    func sceneChanged(to phase: ScenePhaseKind) {
        // The remote may be another model's now.
        guard !isClosed else { return }
        isInBackground = phase == .background
        // Inactive (Control Center, an alert, the app switcher) still shows the dashboard.
        activity.isForeground = phase != .background
        activityChanged()
        switch phase {
        case .active:
            sceneBecame("active")
            becameActive()
        case .inactive:
            sceneBecame("inactive")
        case .background:
            sceneBecame("in background")
            // The app may not come back: a drawing change waiting to be saved is saved now.
            screenDrawing.flush()
            let releases = releasesInBackground
            if releases, let operation = exclusiveOperation, remote.connectionState.isActive {
                record(.connection, "Kept connected in the background", details: [operation])
            } else {
                enteredBackground(releasesRemote: releases)
            }
        }
    }

    enum ScenePhaseKind { case active, inactive, background }

    /// Whether the remote is let go of in the background. A virtual remote stays as it is: its simulated
    /// world pauses with the app anyway.
    private var releasesInBackground: Bool { (settings?.releasesRemoteInBackground ?? true) && !isVirtual }

    /// The app went to the background: the app can't use the remote there (no background mode), so it lets
    /// go of it, without remembering it, so that the remote can sleep or serve another app or iPhone.
    func enteredBackground(releasesRemote: Bool) {
        guard releasesRemote, exclusiveOperation == nil, !isClosed, remote.connectionState.isActive else { return }
        remote.pause()
        idleReason = .pausedInBackground
        record(.connection, "Released while in the background", details: ["pause(): not remembered as a disconnection"])
    }

    /// The app is active again: reconnect what ``enteredBackground(releasesRemote:)`` released.
    func becameActive() {
        // During an exclusive operation the connection is left as it is, until the next activation.
        guard idleReason == .pausedInBackground, exclusiveOperation == nil, !isClosed else { return }
        idleReason = nil
        record(.connection, "Back in the foreground", details: ["resume()"])
        remote.resume()
    }

    /// One stream at a time, in the chosen tap mode, subscribed at once so that no event is missed between
    /// the call and the task's start. maximumAge nil: this test app shows every event, with the delay it
    /// reached the app.
    private func startEvents() {
        stopEvents()
        guard !isClosed else { return }
        let mode = tapMode
        let generation = events.generation
        let stream = remote.events(maximumAge: nil, taps: mode)
        events.mode = mode
        events.task = Task { [weak self] in
            for await event in stream {
                // A stopped or replaced stream, or a model that went away or was closed, delivers nothing
                // more: not even an event already buffered, or a tap released after the stream stopped.
                guard let self, !Task.isCancelled, !self.isClosed, self.events.generation == generation else { return }
                self.received(event, mode: mode)
            }
        }
    }

    /// Ends the stream: XRCKit drops its subscriber, with any tap it held; events in flight are ignored.
    private func stopEvents() {
        events.task?.cancel()
        events.task = nil
        events.mode = nil
        events.generation &+= 1
    }

    // MARK: Connection

    /// Refuses `action` while ``exclusiveOperation`` is set; returns whether it may go on.
    private func remoteIsFree(for action: String, isHaptic: Bool = false) -> Bool {
        // A closed model's remote may be another model's now.
        if isClosed { return false }
        guard let operation = exclusiveOperation else { return true }
        if isHaptic { hapticError = operation } else { commandError = operation }
        record(.failure, "\(action) refused", details: [operation])
        return false
    }

    func chooseRemote() async {
        guard !isSelecting, remoteIsFree(for: "Choosing a remote") else { return }
        isSelecting = true
        defer { isSelecting = false }
        commandError = nil
        do throws(XRCError) {
            let identity = try await remote.select()
            idleReason = nil
            record(.connection, "Remote chosen", details: [identity.name])
        } catch .selectionCancelled {
            record(.connection, "Remote choice cancelled")
        } catch {
            fail("Choosing a remote failed", error)
        }
    }

    /// Selects a remote from the nearby list (``XRCSelectionMode/coreBluetooth`` mode).
    func choose(_ nearby: XRCNearbyRemote) async {
        guard remoteIsFree(for: "Choosing a remote") else { return }
        commandError = nil
        do throws(XRCError) {
            try await remote.select(nearby)
            idleReason = nil
            record(.connection, "Remote chosen", details: [nearby.name])
        } catch {
            fail("Choosing a remote failed", error)
        }
    }

    func connect() {
        guard remoteIsFree(for: "Connect") else { return }
        commandError = nil
        record(.connection, "Connect requested")
        idleReason = nil
        remote.start()
    }

    func disconnect() {
        guard remoteIsFree(for: "Disconnect") else { return }
        commandError = nil
        record(.connection, "Disconnect requested", details: ["Remembered: no automatic connection until Connect"])
        idleReason = .disconnectedByUser
        remote.disconnect()
    }

    func forget() {
        guard remoteIsFree(for: "Forget") else { return }
        commandError = nil
        let name = remote.selection?.name ?? "remote"
        record(.connection, "Forget requested", details: [name])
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
            let pattern = try XRCHapticPattern(effects: [.effect(effect)], name: effect.title.text)
            await play(pattern, title: "Effect", summary: effect.title.text)
        } catch {
            failHaptics("Effect failed", error, details: [effect.title.text])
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
    ///
    /// A play the user asks for ends a running loop. With Loop on (and the Haptics tab in use), it starts a
    /// new loop instead of a single play; when it replaces a loop whose playback is still on the remote, it
    /// starts at that playback's end rather than being refused as busy. The call then returns at once: the
    /// loop plays on its own task.
    private func play(_ pattern: XRCHapticPattern, title: String, summary: String?) async {
        let replacesLoop = hapticLoop.isRunning
        if replacesLoop { hapticLoop.stop(reason: "Another play requested") }
        guard hapticLoop.isEnabled, activity.isActive(.haptics) else {
            _ = await playOnce(pattern, title: title, summary: summary, loopPlay: nil)
            return
        }
        guard remoteIsFree(for: title, isHaptic: true) else { return }
        hapticError = nil
        hapticLoop.start(subject: summary.map { "\(title) · \($0)" } ?? title,
                         afterCurrentEnd: replacesLoop && remote.haptics.isPlaying, haptics: remote.haptics,
                         log: { [weak self] title, details in self?.record(.haptics, title, details: details) },
                         play: { [weak self] number in
                             guard let self else { return .refused("Dashboard closed") }
                             return await self.playOnce(pattern, title: title, summary: summary, loopPlay: number)
                         })
    }

    /// Sends one play and logs how it went; `loopPlay` is its number in a loop.
    private func playOnce(_ pattern: XRCHapticPattern, title: String, summary: String?,
                          loopPlay: Int?) async -> HapticLoop.PlayOutcome {
        guard remoteIsFree(for: title, isHaptic: true) else {
            return .refused(exclusiveOperation ?? "Dashboard closed")
        }
        hapticError = nil
        var details = summary.map { [$0] } ?? []
        if let loopPlay { details.append("Loop, play \(loopPlay)") }
        do throws(XRCError) {
            let playback = try await remote.haptics.play(pattern)
            details.append("\(playback.version.title), expected \(playback.expectedDuration.title)")
            record(.haptics, "\(title) accepted", details: details)
            return .accepted(playback)
        } catch .cancelled where loopPlay != nil {
            // The loop stopped before the remote accepted it: nothing plays, nothing to show as an error.
            record(.haptics, "\(title) cancelled", details: details + ["Loop stopped before the remote accepted it"])
            return .refused(XRCError.cancelled.description)
        } catch {
            failHaptics("\(title) failed", error, details: details)
            return .refused(error.description)
        }
    }

    func identify() async {
        guard !isIdentifying, remoteIsFree(for: "Identify") else { return }
        isIdentifying = true
        defer { isIdentifying = false }
        commandError = nil
        do throws(XRCError) {
            try await remote.identify()
            record(.command, "Identify accepted")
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

    /// Connected to a remote with a screen, and no ``exclusiveOperation``.
    var canShowText: Bool {
        remote.connectionState == .connected && remote.screen.supportsText && exclusiveOperation == nil
    }

    /// Connected to a remote whose screen shows images, and no ``exclusiveOperation``.
    var canShowImage: Bool {
        remote.connectionState == .connected && remote.screen.supportsImages && exclusiveOperation == nil
    }

    /// Sends the edited image, on request only: changing a setting never sends anything.
    func sendImage() async {
        guard remoteIsFree(for: "Image"), screenImageEditor.isReadyToSend, let image = screenImageEditor.image
        else { return }
        commandError = nil
        requestedScreenContent = .image(image)
        let started = ContinuousClock.now
        let summary = [screenImageEditor.title, image.logDescription]
        do throws(XRCError) {
            try await remote.screen.show(image)
            let elapsed = (ContinuousClock.now - started).milliseconds
            record(.command, "Image accepted", details: summary + ["all 1024 bytes acknowledged after \(elapsed) ms"])
        } catch .superseded {
            record(.command, "Image superseded", details: summary + ["a newer request replaced it before it was sent"])
        } catch {
            fail("Image failed", error, details: summary)
        }
    }

    /// Send Drawing: sends the drawing's image once, as the preview shows it, whether Auto Send is on or not.
    func sendDrawing() async {
        guard remoteIsFree(for: "Drawing") else { return }
        // The last stroke may still be converting: send the drawing as it is now.
        await screenDrawing.waitForConversion()
        guard remoteIsFree(for: "Drawing") else { return }
        let image = screenDrawing.image
        commandError = nil
        let started = ContinuousClock.now
        let summary = ["Drawing", image.logDescription]
        do throws(XRCError) {
            try await autoSend.sendNow(image)
            let elapsed = (ContinuousClock.now - started).milliseconds
            record(.command, "Drawing accepted", details: summary + ["all 1024 bytes acknowledged after \(elapsed) ms"])
        } catch .superseded {
            record(.command, "Drawing superseded", details: summary + ["a newer request replaced it before it was sent"])
        } catch {
            fail("Drawing failed", error, details: summary)
        }
    }

    /// Why Auto Send can't send now, or `nil`.
    private var autoSendRefusal: String? {
        if isClosed { return "The dashboard is closed." }
        if let exclusiveOperation { return exclusiveOperation }
        guard remote.connectionState == .connected else { return "The remote isn't connected." }
        guard remote.screen.supportsImages else { return "This remote can't show images." }
        return nil
    }

    /// The drawing's image after each finished stroke, Undo or Redo goes to Auto Send, which sends it only
    /// while it is on.
    private func connectScreenDrawing() {
        screenDrawing.onEdit = { [weak self] image in self?.autoSend.submit(image) }
        autoSend.refusal = { [weak self] in
            guard let self else { return "The dashboard is closed." }
            return self.autoSendRefusal
        }
        autoSend.onSend = { [weak self] image in self?.requestedScreenContent = .image(image) }
        autoSend.record = { [weak self] isFailure, title, details in
            self?.record(isFailure ? .failure : .app, title, details: details)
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
        guard remoteIsFree(for: text.isBlank ? "Clearing the screen" : "Text") else { return }
        commandError = nil
        requestedScreenContent = .text(text)
        let started = ContinuousClock.now
        let summary = [text.logDescription, "\(text.byteCount) bytes"]
        do throws(XRCError) {
            try await remote.screen.show(text)
            let elapsed = (ContinuousClock.now - started).milliseconds
            record(.command, text.isBlank ? "Screen cleared" : "Text accepted",
                       details: summary + ["accepted after \(elapsed) ms"])
        } catch .superseded {
            record(.command, "Text superseded", details: summary + ["a newer text replaced it before it was sent"])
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
        record(.app, "App \(phase)")
    }

    /// Facts for the head of a copied log.
    func reportHeader() -> [String] {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        var lines = ["\(appName) \(version) (\(build)) · iOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(Self.hardwareModel)"]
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
        record(.event, event.kind.title, details: details,
                   date: event.receivedAt.date(now: now, nowDate: nowDate))
        onEvent?(event)
    }

    private func fail(_ title: String, _ error: XRCError, details: [String] = []) {
        commandError = error.description
        record(.failure, title, details: details + [error.description])
    }

    private func failHaptics(_ title: String, _ error: XRCError, details: [String] = []) {
        hapticError = error.hapticExplanation
        record(.failure, title, details: details + [error.description])
    }

    /// Logs how each playback ended, as XRCKit knows it.
    private func trackPlayback() {
        withObservationTracking {
            _ = remote.haptics.lastPlayback
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                // A closed model stops observing.
                guard let self, !self.isClosed else { return }
                self.playbackEnded()
                self.trackPlayback()
            }
        }
    }

    private func playbackEnded() {
        guard let playback = remote.haptics.lastPlayback, playback.id != loggedPlayback,
              let end = playback.end else { return }
        loggedPlayback = playback.id
        var details = [end.title]
        if let endedAt = playback.endedAt {
            details.append("timed on this device: \((endedAt - playback.startedAt).milliseconds) ms (expected \(playback.expectedDuration.title))")
        }
        let name = playback.pattern == nil ? "Identify" : (playback.pattern?.name ?? "Pattern")
        record(end == .notReported ? .failure : .haptics, "\(name) ended", details: details)
    }

    /// Logs changes of availability, connection and device information.
    private func trackState() {
        withObservationTracking {
            _ = remote.availability
            _ = remote.connectionState
            _ = remote.device
            _ = remote.selection
            _ = remote.lastDisconnection
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isClosed else { return }
                self.stateChanged()
                self.trackState()
            }
        }
    }

    private func stateChanged() {
        let new = ObservedState(remote)
        let old = observed
        observed = new
        if new.availability != old.availability {
            record(.bluetooth, "Bluetooth \(new.availability.title.lowercased())")
        }
        // The connection ended, even if a reconnection already followed: what repeats or sends by itself
        // stops for good, and nothing resumes with the next connection.
        if new.lastDisconnection != old.lastDisconnection || (old.connectionState == .connected && new.connectionState != .connected) {
            hapticLoop.stop(reason: "Disconnected")
            autoSend.stop(reason: "The remote disconnected.")
        }
        if new.connectionState != old.connectionState {
            var details: [String] = []
            if old.connectionState == .connected, let last = remote.lastDisconnection {
                details.append("reason: \(last.reason.description)")
            }
            record(.connection, new.connectionState.title, details: details)
            // A reconnection never starts a hidden tab's work: the reconciliation keeps what is shown.
            activityChanged()
        }
        if new.device != old.device, let device = new.device {
            let features = device.capabilities.features.count
            record(.device, "Firmware \(device.firmwareVersion ?? "version not reported")",
                       details: [device.support.title, "\(features) features"])
        }
    }

    private struct ObservedState {
        var availability: XRCAvailability = .notStarted
        var connectionState: XRCConnectionState = .noSelection
        var device: XRCDeviceInfo?
        var lastDisconnection: XRCDisconnection?

        init() {}

        @MainActor
        init(_ remote: XRCRemote) {
            availability = remote.availability
            connectionState = remote.connectionState
            device = remote.device
            lastDisconnection = remote.lastDisconnection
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

/// Holds the event stream's task and cancels it when its owner, the model, goes away without ``XRCDashboardModel/close()``.
private final class EventsSubscription {
    var task: Task<Void, Never>?
    /// The tap mode of the open stream.
    var mode: XRCTapMode?
    /// Changes each time a stream stops: a late event of an older stream is recognized and dropped.
    var generation = 0

    deinit {
        task?.cancel()
    }
}

#endif
