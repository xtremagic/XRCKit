import Foundation
import Observation
import XRCKit
import XRCKitTesting

/// Which remote XRCDemo works with.
enum RemoteMode: String, CaseIterable, Identifiable, Sendable {
    /// An XRC remote, over Bluetooth.
    case physical
    /// A remote simulated by XRCKitTesting: no Bluetooth, no permission, works in the iOS Simulator.
    case virtual

    var id: Self { self }

    var title: String {
        switch self {
        case .physical: "Physical Remote"
        case .virtual: "Virtual Remote"
        }
    }

    var shortTitle: String {
        switch self {
        case .physical: "Physical"
        case .virtual: "Virtual"
        }
    }

    var symbol: String {
        switch self {
        case .physical: "dot.radiowaves.left.and.right"
        case .virtual: "cube.transparent"
        }
    }
}

/// The app's state across modes: the chosen mode, remembered between launches, and the ``DemoModel`` of
/// that mode. Switching mode closes the current model and creates a new one: a physical ``XRCRemote`` is
/// never created in virtual mode, so the virtual remote needs no Bluetooth permission.
@MainActor
@Observable
final class DemoSession {
    static let modeKey = "XRCDemo.remoteMode"

    private(set) var mode: RemoteMode
    private(set) var model: DemoModel
    /// Virtual mode: the simulated environment and its remote.
    private(set) var simulator: XRCSimulator?
    private(set) var virtualRemote: XRCVirtualRemote?
    /// The Virtual Remote panel.
    var isShowingVirtualControls = false
    /// The virtual remote's tilt set in the panel, in degrees: kept while the panel is closed.
    var virtualPitch: Double = 0
    var virtualRoll: Double = 0
    /// Changes with each mode switch: the screens start again from the new model.
    private(set) var generation = 0
    let log: EventLog

    @ObservationIgnored private let defaults: UserDefaults

    init(mode: RemoteMode? = nil, defaults: UserDefaults = .standard, log: EventLog = EventLog()) {
        let mode = mode ?? defaults.string(forKey: Self.modeKey).flatMap(RemoteMode.init(rawValue:)) ?? .physical
        self.mode = mode
        self.defaults = defaults
        self.log = log
        (model, simulator, virtualRemote) = Self.make(mode, log: log)
    }

    func switchMode(to newMode: RemoteMode) {
        guard newMode != mode else { return }
        model.close()
        virtualRemote?.stopMotion()
        mode = newMode
        defaults.set(newMode.rawValue, forKey: Self.modeKey)
        isShowingVirtualControls = false
        virtualPitch = 0
        virtualRoll = 0
        generation += 1
        log.append(.app, "Switched to \(newMode.title)",
                   details: [newMode == .virtual ? "Simulated by XRCKitTesting: no Bluetooth" : "Bluetooth"])
        (model, simulator, virtualRemote) = Self.make(newMode, log: log)
    }

    private static func make(_ mode: RemoteMode, log: EventLog) -> (DemoModel, XRCSimulator?, XRCVirtualRemote?) {
        switch mode {
        case .physical:
            return (DemoModel(remote: XRCRemote(), mode: .physical, log: log), nil, nil)
        case .virtual:
            let simulator = XRCSimulator(timing: .realTime)
            let virtual = simulator.addRemote(name: "XRC Virtual", firmware: .v2_1_2)
            // At rest on a table, with a little sensor noise.
            virtual.startMotion(.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 1))
            var configuration = XRCConfiguration()
            configuration.selectionKey = "virtual"
            let remote = simulator.makeRemote(configuration: configuration)
            return (DemoModel(remote: remote, mode: .virtual, log: log), simulator, virtual)
        }
    }
}
