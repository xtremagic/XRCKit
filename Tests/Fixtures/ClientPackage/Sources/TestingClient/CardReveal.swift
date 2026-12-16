import Observation
import XRCKit

/// A small piece of app logic, as an app would write it with XRCKit alone: a double tap on the remote shows
/// a card on its screen and confirms with a vibration. The tests drive it with a virtual remote.
@MainActor
@Observable
public final class CardReveal {
    public let remote: XRCRemote
    public var card: XRCScreenText
    public private(set) var revealCount = 0
    public private(set) var lastError: XRCError?

    @ObservationIgnored private var listening: Task<Void, Never>?

    public init(remote: XRCRemote, card: XRCScreenText) {
        self.remote = remote
        self.card = card
    }

    /// Starts listening for double taps.
    public func start() {
        listening?.cancel()
        let events = remote.events()
        listening = Task { [weak self] in
            for await event in events where event.kind == .doubleTap {
                await self?.reveal()
            }
        }
    }

    public func stop() {
        listening?.cancel()
        listening = nil
    }

    private func reveal() async {
        do throws(XRCError) {
            try await remote.screen.show(card)
            try await remote.vibrate(.short)
            revealCount += 1
        } catch {
            lastError = error
        }
    }
}
