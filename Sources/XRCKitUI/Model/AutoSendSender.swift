#if os(iOS)
import Foundation
import Observation
import XRCKit

/// Sends the Screen tab's drawing to the remote: once on request (Send Drawing), or after each finished
/// stroke, Undo and Redo while Auto Send is on.
///
/// The pacing is XRCKit's own (`XRCScreen`): one thing is written to the screen at a time, at least 200 ms
/// apart and not during a vibration requested through XRCKit, and a request still waiting for its turn is
/// replaced by a newer one (it throws `superseded`). So at most one image is being written and one waits
/// behind it, the newest change replaces a waiting one, and the last change is the last image written. This
/// type adds only what that queue doesn't know:
///
/// - Nothing is sent unless Auto Send is on, the drawing is shown (``setActive(_:)``) and the remote is
///   connected and free (``refusal``). Turning Auto Send on sends nothing: the next stroke does.
/// - An image equal to the one the screen will end up with is not sent again.
/// - A stop (Auto Send turned off, the drawing hidden, a disconnection, an exclusive operation, the
///   dashboard closed) cancels the automatic image still waiting for its turn and lets the one being written
///   finish. Nothing more is sent until the user turns Auto Send on again.
/// - A failure stops Auto Send, and is never retried.
///
/// The editor (``ScreenDrawingEditor/onEdit``) passes on one image per finished stroke, Undo or Redo, never
/// during a gesture, and never for Clear Drawing, Invert, a setting or a restored drawing.
@MainActor
@Observable
final class AutoSendSender {
    enum State: Equatable {
        /// Nothing being sent.
        case idle
        /// An image is with XRCKit: being written, or waiting for its turn (200 ms after the previous write,
        /// the end of a vibration).
        case sending
        /// A newer image waits behind the one being written; a newer change replaces it.
        case waiting
        /// The app stopped Auto Send, for this reason, until the user turns it on again.
        case stopped(String)
    }

    /// The user's switch. Off by default and at every launch. Turning it on sends nothing by itself; it is
    /// switched back off, with the reason in ``state``, when nothing can be sent.
    var isOn = false {
        didSet {
            guard !isApplying, isOn != oldValue else { return }
            if isOn { started() } else { ended() }
        }
    }

    /// Why the app last stopped Auto Send; cleared when the user turns it on or off.
    private(set) var stopReason: String?
    /// Automatic images the remote acknowledged since Auto Send was turned on (for the log).
    private(set) var acknowledgedCount = 0
    /// The drawing is shown: Drawing chosen, the Screen tab in use.
    private(set) var isActive = false

    /// The images handed to XRCKit and not yet answered, oldest first. Bounded: XRCKit answers a waiting
    /// request as soon as a newer one replaces it, so it holds at most the image being written and one
    /// waiting (plus, for a moment, a replaced one whose answer hasn't been handled yet).
    private var requests: [Request] = []

    /// Why nothing may be sent now (not connected, an exclusive operation…), or `nil`. Set by the dashboard.
    @ObservationIgnored var refusal: (@MainActor () -> String?)?
    /// Adds a line to the dashboard's log. Set by the dashboard.
    @ObservationIgnored var record: (@MainActor (_ isFailure: Bool, _ title: String, _ details: [String]) -> Void)?
    /// Called for each image handed to XRCKit, automatic or not. Set by the dashboard.
    @ObservationIgnored var onSend: (@MainActor (XRCScreenImage) -> Void)?

    @ObservationIgnored private let remote: XRCRemote
    /// Set while this type changes ``isOn`` itself: there is no user action to handle.
    @ObservationIgnored private var isApplying = false

    private struct Request {
        let id: UUID
        let image: XRCScreenImage
        let isAutomatic: Bool
        let task: Task<Result<Void, XRCError>, Never>
    }

    init(remote: XRCRemote) {
        self.remote = remote
    }

    var state: State {
        if requests.count > 1 { return .waiting }
        if !requests.isEmpty { return .sending }
        if let stopReason { return .stopped(stopReason) }
        return .idle
    }

    /// The drawing's image after a finished stroke, Undo or Redo: sent if Auto Send is on, unless the screen
    /// will already show it.
    func submit(_ image: XRCScreenImage) {
        guard isOn, isActive else { return }
        if let reason = refusal?() {
            stop(reason: reason)
            return
        }
        if requests.last?.image == image { return }
        // The automatic image still waiting is replaced now, rather than when XRCKit gets the new one: at most
        // one automatic image waits, however fast the strokes come.
        if let newest = requests.last, newest.isAutomatic, !isBeingWritten(newest) {
            newest.task.cancel()
            requests.removeLast()
        }
        // What the screen ends up with if nothing more is sent: the image being written, or the last one
        // acknowledged on this connection. Back to it (an undo, say), there is nothing to send.
        if let target = requests.last?.image {
            if target == image { return }
        } else if remote.screen.lastContent == .image(image) {
            return
        }
        send(image, isAutomatic: true)
    }

    /// Send Drawing: sends `image` now, whatever the screen shows and whether Auto Send is on, and returns
    /// once the remote acknowledged it. The caller checks that the remote is free and logs the outcome.
    /// - Throws: `XRCScreen.show(_:)`'s errors, `superseded` included.
    func sendNow(_ image: XRCScreenImage) async throws(XRCError) {
        try await send(image, isAutomatic: false).value.get()
    }

    /// Whether the drawing is shown and in use. `false` stops Auto Send; nothing restarts by itself when the
    /// drawing is shown again.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if !active { stop(reason: "The drawing is no longer shown.") }
    }

    /// Stops Auto Send for `reason` (a disconnection, an exclusive operation, the dashboard closing): the
    /// automatic image still waiting is cancelled, the switch goes off and ``state`` shows the reason. Does
    /// nothing if Auto Send is off.
    func stop(reason: String) {
        guard isOn else { return }
        cancelWaitingImages()
        stopReason = reason
        isApplying = true
        isOn = false
        isApplying = false
        record?(false, "Auto Send stopped", [reason, acknowledgedSummary])
    }

    // MARK: Private

    private func started() {
        stopReason = nil
        if let reason = isActive ? refusal?() : "The drawing isn't shown." {
            stopReason = reason
            isApplying = true
            isOn = false
            isApplying = false
            record?(true, "Auto Send refused", [reason])
            return
        }
        acknowledgedCount = 0
        record?(false, "Auto Send on", ["the drawing is sent after each stroke, Undo and Redo"])
    }

    private func ended() {
        stopReason = nil
        cancelWaitingImages()
        record?(false, "Auto Send off", [acknowledgedSummary])
    }

    private var acknowledgedSummary: String {
        acknowledgedCount == 1 ? "1 image acknowledged" : "\(acknowledgedCount) images acknowledged"
    }

    /// Cancels the automatic images XRCKit hasn't started writing. The one being written finishes: stopping
    /// it midway would leave the remote's image buffer incomplete, for no visible gain.
    private func cancelWaitingImages() {
        for request in requests where request.isAutomatic && !isBeingWritten(request) {
            request.task.cancel()
        }
        requests.removeAll { $0.isAutomatic && $0.task.isCancelled }
    }

    /// Whether XRCKit is writing this request's image now (rather than holding it for its turn, or not having
    /// received it yet).
    private func isBeingWritten(_ request: Request) -> Bool {
        remote.screen.transfer?.image == request.image && remote.screen.pending != .image(request.image)
    }

    @discardableResult
    private func send(_ image: XRCScreenImage, isAutomatic: Bool) -> Task<Result<Void, XRCError>, Never> {
        let id = UUID()
        let task = Task { [weak self, remote] () -> Result<Void, XRCError> in
            let result: Result<Void, XRCError>
            do throws(XRCError) {
                try await remote.screen.show(image)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            self?.finished(id, wasAutomatic: isAutomatic, result)
            return result
        }
        requests.append(Request(id: id, image: image, isAutomatic: isAutomatic, task: task))
        onSend?(image)
        return task
    }

    private func finished(_ id: UUID, wasAutomatic: Bool, _ result: Result<Void, XRCError>) {
        // Already gone if it was replaced or cancelled here; it may still have been written just before.
        requests.removeAll { $0.id == id }
        guard wasAutomatic else { return }
        switch result {
        case .success:
            acknowledgedCount += 1
        case .failure(.superseded), .failure(.cancelled):
            // Replaced by a newer image or screen request, or cancelled by a stop.
            break
        case .failure(let error):
            guard isOn else { return }
            record?(true, "Auto Send failed", [error.description])
            stop(reason: error == .notConnected ? "The remote disconnected." : error.description)
        }
    }
}
#endif
