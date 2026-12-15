import Foundation

/// The inputs of one connection (button, magnet) and the rules that turn reports into events.
///
/// Rules, for every generation:
/// - an initial read is a state, never an event;
/// - a level (button, magnet) produces an event only when it changes from a known state, or when a
///   firmware 2.1.x reports a set bit for a state not known yet (see `applyLegacy`);
/// - a pulse (tap, double tap) produces an event each time it is reported;
/// - with sequence numbers (2.2), duplicated or older records are ignored, and gaps are counted.
struct Inputs: Equatable {
    private(set) var button: Bool?
    private(set) var magnet: Bool?
    private(set) var bootID: UInt32?
    private(set) var lastSequence: UInt8?
    /// Remote events not received since the last event delivered.
    private(set) var missedSinceDelivered = 0

    struct Output: Equatable {
        var kind: XRCEvent.Kind
        var sequence: XRCEventSequence?
    }

    // MARK: Firmware 2.1.x

    /// The Event value read at connection. Only set bits are trusted: the firmware starts from 0 at boot
    /// whatever the real state is, so a clear bit may be stale. An empty value (nothing reported since boot)
    /// leaves both inputs unknown. Pulse bits are ignored.
    mutating func setLegacyInitial(_ data: Data) {
        guard let flags = LegacyEventFlags(data) else { return }
        button = flags.button ? true : nil
        magnet = flags.magnet ? true : nil
    }

    /// An Event notification.
    ///
    /// A notification with a pulse bit was sent for the tap: its level bits are ignored (they may be the
    /// stale boot value). Otherwise it was sent for a button or magnet change: a known state that differs
    /// is a change; for an unknown state, only a set bit is trusted, and it is an event (the bit was set
    /// after the initial read, so by a change), while a clear bit leaves the state unknown.
    mutating func applyLegacy(_ data: Data) -> [Output] {
        guard let flags = LegacyEventFlags(data) else { return [] }
        if flags.tap || flags.doubleTap {
            var outputs: [Output] = []
            if flags.tap { outputs.append(Output(kind: .tap)) }
            if flags.doubleTap { outputs.append(Output(kind: .doubleTap)) }
            return outputs
        }
        var outputs: [Output] = []
        if let kind = Self.level(&button, reported: flags.button, on: .buttonPressed, off: .buttonReleased) {
            outputs.append(Output(kind: kind))
        }
        if let kind = Self.level(&magnet, reported: flags.magnet, on: .magnetDetected, off: .magnetRemoved) {
            outputs.append(Output(kind: kind))
        }
        return outputs
    }

    private static func level(_ state: inout Bool?, reported: Bool, on: XRCEvent.Kind, off: XRCEvent.Kind) -> XRCEvent.Kind? {
        switch state {
        case nil where reported:
            state = true
            return on
        case nil:
            return nil
        case let known? where known != reported:
            state = reported
            return reported ? on : off
        default:
            return nil
        }
    }

    // MARK: Protocol 2.2

    /// Input State read at connection: true levels, and the numbering baseline.
    mutating func setInitial(_ state: InputStateRecord, button hasButton: Bool, magnet hasMagnet: Bool) {
        button = hasButton ? state.button : nil
        magnet = hasMagnet ? state.magnet : nil
        bootID = state.bootID
        lastSequence = state.sequence
        missedSinceDelivered = 0
    }

    /// An Input Events record. Records from another boot of the remote, duplicates and older records are
    /// ignored. A level record produces an event if it changes the state, or if records were lost just
    /// before it: the remote reports a level only when it changes, so the opposite change was among them.
    mutating func apply(_ record: InputEventRecord) -> Output? {
        guard record.bootID == bootID, let last = lastSequence else { return nil }
        let gap = record.sequence &- last
        guard gap != 0, gap < 128 else { return nil }
        lastSequence = record.sequence
        missedSinceDelivered += Int(gap) - 1
        let kind: XRCEvent.Kind?
        switch record.kind {
        case .button?:
            kind = Self.change(&button, to: record.state, on: .buttonPressed, off: .buttonReleased, afterLoss: gap > 1)
        case .magnet?:
            kind = Self.change(&magnet, to: record.state, on: .magnetDetected, off: .magnetRemoved, afterLoss: gap > 1)
        case .tap?:
            kind = .tap
        case .doubleTap?:
            kind = .doubleTap
        case nil:
            kind = nil   // a kind this version doesn't know: numbered, not delivered
        }
        guard let kind else { return nil }
        let output = Output(kind: kind, sequence: XRCEventSequence(number: Int(record.sequence),
                                                                   missedBefore: missedSinceDelivered))
        missedSinceDelivered = 0
        return output
    }

    private static func change(_ state: inout Bool?, to value: Bool, on: XRCEvent.Kind, off: XRCEvent.Kind,
                               afterLoss: Bool) -> XRCEvent.Kind? {
        guard let known = state else {
            state = value
            return nil
        }
        state = value
        return known != value || afterLoss ? (value ? on : off) : nil
    }
}
