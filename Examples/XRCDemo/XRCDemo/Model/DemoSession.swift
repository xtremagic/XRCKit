import Foundation
import Observation
import XRCKit
import XRCKitTesting
import XRCKitUI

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

/// The app's state across modes: the chosen mode, remembered between launches, and the dashboard's model
/// (`XRCDashboardModel`) of that mode. Switching mode closes the current model and creates a new one: a physical ``XRCRemote`` is
/// never created in virtual mode, so the virtual remote needs no Bluetooth permission.
@MainActor
@Observable
final class DemoSession {
    static let modeKey = "XRCDemo.remoteMode"

    private(set) var mode: RemoteMode
    private(set) var model: XRCDashboardModel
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
    /// Auto Connect (`XRCConfiguration.connectsAutomatically` of the remotes created from now on, at the
    /// next launch or when switching modes) and Release in Background, shown in the Remote tab.
    let settings: XRCDashboardSettings

    @ObservationIgnored private let defaults: UserDefaults

    init(mode: RemoteMode? = nil, defaults: UserDefaults = .standard) {
        let mode = mode ?? defaults.string(forKey: Self.modeKey).flatMap(RemoteMode.init(rawValue:)) ?? .physical
        self.mode = mode
        self.defaults = defaults
        settings = XRCDashboardSettings(defaults: defaults, keyPrefix: "XRCDemo", note: "Neither applies to the virtual remote.")
        (model, simulator, virtualRemote) = Self.make(mode, settings: settings, continuing: nil)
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
        model.addLogEntry("Switched to \(newMode.title)",
                          details: [newMode == .virtual ? "Simulated by XRCKitTesting: no Bluetooth" : "Bluetooth"])
        // The new model continues the same log.
        (model, simulator, virtualRemote) = Self.make(newMode, settings: settings, continuing: model)
    }

    private static func make(_ mode: RemoteMode, settings: XRCDashboardSettings,
                             continuing previous: XRCDashboardModel?) -> (XRCDashboardModel, XRCSimulator?, XRCVirtualRemote?) {
        var configuration = XRCConfiguration()
        configuration.connectsAutomatically = settings.connectsAutomatically
        switch mode {
        case .physical:
            return (XRCDashboardModel(remote: XRCRemote(configuration: configuration), settings: settings,
                                      continuing: previous), nil, nil)
        case .virtual:
            let simulator = XRCSimulator(timing: .realTime)
            let virtual = simulator.addRemote(name: "XRC Virtual", firmware: .v2_1_2)
            // At rest on a table, with a little sensor noise.
            virtual.startMotion(.flat().noise(acceleration: 0.004, rotationRate: 0.3, seed: 1))
            // Its own key and its own simulated Bluetooth: the virtual remote never affects the physical one.
            configuration.selectionKey = "virtual"
            let remote = simulator.makeRemote(configuration: configuration)
            return (XRCDashboardModel(remote: remote, settings: settings, continuing: previous),
                    simulator, virtual)
        }
    }
}
