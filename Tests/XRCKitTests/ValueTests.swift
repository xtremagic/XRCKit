import Foundation
import Testing
@testable import XRCKit

@Suite("Protocol values and configuration")
struct ValueTests {
    @Test("Capabilities are decoded")
    func capabilities() throws {
        let caps = try #require(XRCCapabilities(Data([2, 2, 0x07, 0, 0, 0x80])))
        #expect(caps.major == 2 && caps.minor == 2)
        #expect(caps.isSupported)
        #expect(caps.has(XRCCapabilities.buttonFeature))
        #expect(caps.has(XRCCapabilities.identifyFeature))
        #expect(caps.features & 0x8000_0000 != 0)
        #expect(XRCCapabilities(Data([2, 2, 0])) == nil)
        #expect(XRCCapabilities(Data([2, 1, 0, 0, 0, 0]))?.isSupported == false)
        #expect(XRCCapabilities(Data([1, 9, 0, 0, 0, 0]))?.isSupported == false)
        #expect(XRCCapabilities(Data([3, 0, 0, 0, 0, 0]))?.isSupported == true)
    }

    @Test("Button reports are decoded strictly")
    func buttonReport() {
        #expect(ButtonReport(Data([1, 42])) == ButtonReport(isPressed: true, sequence: 42))
        #expect(ButtonReport(Data([0, 255])) == ButtonReport(isPressed: false, sequence: 255))
        #expect(ButtonReport(Data([2, 0])) == nil)
        #expect(ButtonReport(Data([1])) == nil)
    }

    @Test("Bluetooth SIG identifiers use the base UUID")
    func baseUUID() {
        #expect(XRCProtocol.firmwareRevision.uuidString == "00002A26-0000-1000-8000-00805F9B34FB")
        #expect(XRCProtocol.deviceInformation.uuidString == "0000180A-0000-1000-8000-00805F9B34FB")
    }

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

    @Test("Descriptions are readable")
    func descriptions() {
        #expect(XRCError.bluetoothUnavailable(.poweredOff).description == "Bluetooth is unavailable (powered off).")
        #expect(XRCConnectionState.waitingForRemote.description == "waiting for remote")
        #expect(XRCEvent.Kind.buttonPressed.description == "button pressed")
    }
}
