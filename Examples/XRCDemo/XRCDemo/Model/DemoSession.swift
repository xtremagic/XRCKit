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
    static let autoConnectKey = "XRCDemo.connectsAutomatically"
    static let releasesInBackgroundKey = "XRCDemo.releasesRemoteInBackground"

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

    /// The Auto Connect setting: `XRCConfiguration.connectsAutomatically` of the remotes created from now on
    /// (at the next launch, or when switching modes).
    var connectsAutomatically: Bool {
        didSet { defaults.set(connectsAutomatically, forKey: Self.autoConnectKey) }
    }
    /// Lets go of the remote (`pause()`) while XRCDemo is in the background.
    var releasesRemoteInBackground: Bool {
        didSet { defaults.set(releasesRemoteInBackground, forKey: Self.releasesInBackgroundKey) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(mode: RemoteMode? = nil, defaults: UserDefaults = .standard, log: EventLog = EventLog()) {
        let mode = mode ?? defaults.string(forKey: Self.modeKey).flatMap(RemoteMode.init(rawValue:)) ?? .physical
        self.mode = mode
        self.defaults = defaults
        self.log = log
        let connectsAutomatically = defaults.object(forKey: Self.autoConnectKey) as? Bool ?? true
        self.connectsAutomatically = connectsAutomatically
        releasesRemoteInBackground = defaults.object(forKey: Self.releasesInBackgroundKey) as? Bool ?? true
        (model, simulator, virtualRemote) = Self.make(mode, connectsAutomatically: connectsAutomatically, log: log)
        #if DEBUG
        if let virtualRemote { CalibrationSynthetic.actOutTurns(model.calibration, with: virtualRemote) }
        #endif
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
        (model, simulator, virtualRemote) = Self.make(newMode, connectsAutomatically: connectsAutomatically, log: log)
        #if DEBUG
        if let virtualRemote { CalibrationSynthetic.actOutTurns(model.calibration, with: virtualRemote) }
        #endif
    }

    /// The scene's phase changed.
    func sceneChanged(to phase: ScenePhaseKind) {
        switch phase {
        case .active:
            model.sceneBecame("active")
            model.becameActive()
        case .inactive:
            model.sceneBecame("inactive")
        case .background:
            model.sceneBecame("in background")
            // The virtual remote stays as it is: its simulated world pauses with the app anyway.
            model.enteredBackground(releasesRemote: releasesRemoteInBackground && mode == .physical)
        }
    }

    enum ScenePhaseKind { case active, inactive, background }

    private static func make(_ mode: RemoteMode, connectsAutomatically: Bool,
                             log: EventLog) -> (DemoModel, XRCSimulator?, XRCVirtualRemote?) {
        var configuration = XRCConfiguration()
        configuration.connectsAutomatically = connectsAutomatically
        switch mode {
        case .physical:
            return (DemoModel(remote: XRCRemote(configuration: configuration), mode: .physical,
                              connectsAutomatically: connectsAutomatically, log: log), nil, nil)
        case .virtual:
            let simulator = XRCSimulator(timing: .realTime)
            let virtual = simulator.addRemote(name: "XRC Virtual", firmware: .v2_1_2)
            // At rest on a table, with a little sensor noise.
            virtual.startMotion(.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 1))
            // Its own key and its own simulated Bluetooth: the virtual remote never affects the physical one.
            configuration.selectionKey = "virtual"
            let remote = simulator.makeRemote(configuration: configuration)
            return (DemoModel(remote: remote, mode: .virtual, connectsAutomatically: connectsAutomatically, log: log),
                    simulator, virtual)
        }
    }
}
