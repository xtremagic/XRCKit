import Foundation
import Testing
@testable import XRCKit

@MainActor
@Suite("Core Bluetooth central")
struct CoreBluetoothCentralTests {
    private let willRestore = NSSelectorFromString("centralManager:willRestoreState:")

    @Test("Without restoration, the manager's delegate doesn't implement willRestoreState (no API misuse)")
    func noRestorationNoWillRestore() {
        let delegate = CoreBluetoothCentral.makeManagerDelegate(restoring: false)
        #expect(!delegate.responds(to: willRestore))
        #expect(delegate.responds(to: NSSelectorFromString("centralManagerDidUpdateState:")))
        #expect(delegate.responds(to: NSSelectorFromString("centralManager:didConnectPeripheral:")))
        #expect(delegate.responds(to: NSSelectorFromString("centralManager:didDisconnectPeripheral:error:")))
    }

    @Test("With restoration, the manager's delegate receives the restored state")
    func restorationGetsWillRestore() {
        let delegate = CoreBluetoothCentral.makeManagerDelegate(restoring: true)
        #expect(delegate.responds(to: willRestore))
        #expect(delegate.responds(to: NSSelectorFromString("centralManagerDidUpdateState:")))
    }
}
