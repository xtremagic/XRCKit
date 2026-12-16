import Foundation
import XRCKit
import XRCKitTesting

/// Collects the values of one stream in the background.
@MainActor
final class Recorder<Value: Sendable> {
    private(set) var values: [Value] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<Value>) {
        task = Task { @MainActor [weak self] in
            for await value in stream { self?.values.append(value) }
        }
    }

    func cancel() { task?.cancel() }
}

extension Recorder where Value == XRCEvent {
    var kinds: [XRCEvent.Kind] { values.map(\.kind) }
}

/// A simulator with one virtual remote, and an app connected to it.
@MainActor
func connectedRemote(firmware: XRCVirtualFirmware = .v2_1_2)
    async throws -> (simulator: XRCSimulator, virtual: XRCVirtualRemote, remote: XRCRemote) {
    let simulator = XRCSimulator()
    let virtual = simulator.addRemote(firmware: firmware)
    let remote = try await simulator.makeRemote(connectedTo: virtual)
    return (simulator, virtual, remote)
}

func ms(_ value: Int) -> Duration { .milliseconds(value) }
