import Foundation
import Testing
@testable import XRCKit
@testable import XRCKitTesting

@Suite("Protocol values and configuration")
struct ValueTests {
    @Test("Automatic mode follows the app's Info.plist")
    func automaticMode() {
        let declared: [String: Any] = ["NSAccessorySetupKitSupports": ["Bluetooth"]]
        #if os(iOS)
        #expect(XRCRemote.resolve(.automatic, infoDictionary: declared) == .accessorySetupKit)
        #else
        #expect(XRCRemote.resolve(.automatic, infoDictionary: declared) == .coreBluetooth)
        #endif
        #expect(XRCRemote.resolve(.automatic, infoDictionary: ["NSAccessorySetupKitSupports": ["WiFi"]]) == .coreBluetooth)
        #expect(XRCRemote.resolve(.automatic, infoDictionary: [:]) == .coreBluetooth)
        #expect(XRCRemote.resolve(.automatic, infoDictionary: nil) == .coreBluetooth)
        #expect(XRCRemote.resolve(.coreBluetooth, infoDictionary: declared) == .coreBluetooth)
        #expect(XRCRemote.resolve(.accessorySetupKit, infoDictionary: [:]) == .accessorySetupKit)
    }

    @Test("The default remote resolves its mode and stays inactive")
    @MainActor
    func defaultRemote() async {
        let remote = XRCRemote()
        await Task.yield()
        #expect(remote.selectionMode != .automatic)
        #expect(remote.availability == .notStarted)
    }

    @Test("The selection is stored in UserDefaults")
    @MainActor
    func store() throws {
        let suite = "XRCKitTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSelectionStore(defaults: defaults)
        #expect(store.selection == nil)
        let identity = XRCRemoteIdentity(id: UUID(), name: "XRC-0001")
        store.selection = identity
        #expect(UserDefaultsSelectionStore(defaults: defaults).selection == identity)
        store.selection = nil
        #expect(UserDefaultsSelectionStore(defaults: defaults).selection == nil)
    }

    @Test("Each selection key remembers its own remote; no key keeps the 0.1 storage")
    @MainActor
    func storeKeys() throws {
        let suite = "XRCKitTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let left = XRCRemoteIdentity(id: UUID(), name: "XRC-L")
        let right = XRCRemoteIdentity(id: UUID(), name: "XRC-R")
        UserDefaultsSelectionStore(defaults: defaults, selectionKey: "left").selection = left
        UserDefaultsSelectionStore(defaults: defaults, selectionKey: "right").selection = right
        #expect(UserDefaultsSelectionStore(defaults: defaults, selectionKey: "left").selection == left)
        #expect(UserDefaultsSelectionStore(defaults: defaults, selectionKey: "right").selection == right)
        #expect(UserDefaultsSelectionStore(defaults: defaults).selection == nil)
        #expect(defaults.data(forKey: "XRCKit.selection.v1.left") != nil)
    }

    @Test("Descriptions are readable")
    func descriptions() {
        #expect(XRCError.bluetoothUnavailable(.poweredOff).description == "Bluetooth is unavailable (powered off).")
        #expect(XRCConnectionState.waitingForRemote.description == "waiting for remote")
        #expect(XRCEvent.Kind.buttonPressed.description == "button pressed")
        #expect(XRCDisconnection.Reason.connectionLost.description == "connection lost")
        #expect(XRCFeature.allCases.count == 13)
        #expect(XRCEvent.Kind.allCases.count == 6)
        #expect(XRCVibration.Strength.allCases == [.light, .medium, .strong])
        #expect(XRCFeature.eventTimestamps.description == "event timestamps")
        #expect(XRCFirmwareSupport.assumedCompatible.description == "assumed compatible")
        #expect(XRCError.unsupported(.screenImage).description == "The remote doesn't support this feature (screen image).")
    }
}
