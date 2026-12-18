internal import CoreBluetooth
import Foundation

/// ``XRCCentral`` on Core Bluetooth. The manager is created on first use, on the main queue.
@MainActor
final class CoreBluetoothCentral: NSObject, XRCCentral {
    var onEvent: (@MainActor (XRCCentralEvent) -> Void)?

    /// GATT operations that get no answer within this delay fail with ``XRCError/timedOut``.
    static let operationTimeout: Duration = .seconds(10)

    private let restoreIdentifier: String?
    private var manager: CBCentralManager?
    /// The manager's delegate (the manager holds it weakly). Only a restoring central gets a delegate that
    /// implements `centralManager(_:willRestoreState:)`: Core Bluetooth reports an API misuse when a delegate
    /// implements it without a restore identifier.
    private var managerDelegate: CentralManagerDelegate?
    private var wantsScan = false
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var discovery: [UUID: Discovery] = [:]
    private var pending: [OperationKey: [Pending]] = [:]

    private struct Discovery {
        var servicesLeft = 0
        var attributes: Set<UUID> = []
    }

    private enum Kind: Hashable { case read, write, notify }

    private struct OperationKey: Hashable {
        var peripheral: UUID
        var attribute: UUID
        var kind: Kind
    }

    private struct Pending {
        let token = UUID()
        let continuation: CheckedContinuation<Result<Data, XRCError>, Never>
    }

    /// Core Bluetooth needs restore identifiers unique within the app: a central whose identifier is
    /// already in use runs without restoration.
    private static var restoreIdentifiersInUse: Set<String> = []
    private var ownsRestoreIdentifier = false

    init(restoreIdentifier: String?) {
        self.restoreIdentifier = restoreIdentifier
    }

    isolated deinit {
        if ownsRestoreIdentifier, let restoreIdentifier { Self.restoreIdentifiersInUse.remove(restoreIdentifier) }
    }

    // MARK: XRCCentral

    func activate() {
        guard manager == nil else { return }
        var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
        // After deactivate(), this central still owns its identifier: its new manager restores too.
        if let restoreIdentifier, ownsRestoreIdentifier || !Self.restoreIdentifiersInUse.contains(restoreIdentifier) {
            Self.restoreIdentifiersInUse.insert(restoreIdentifier)
            ownsRestoreIdentifier = true
            options[CBCentralManagerOptionRestoreIdentifierKey] = restoreIdentifier
        }
        let delegate = Self.makeManagerDelegate(restoring: ownsRestoreIdentifier)
        delegate.owner = self
        managerDelegate = delegate
        manager = CBCentralManager(delegate: delegate, queue: nil, options: options)
    }

    func deactivate() {
        guard let manager else { return }
        // Detach the manager and its peripherals first: nothing they report from now on reaches XRCKit.
        managerDelegate?.owner = nil
        manager.delegate = nil
        for (id, peripheral) in peripherals {
            peripheral.delegate = nil
            if manager.state == .poweredOn { manager.cancelPeripheralConnection(peripheral) }
            failAll(on: id, with: .notConnected)
        }
        if manager.state == .poweredOn, manager.isScanning { manager.stopScan() }
        for key in pending.keys {
            while finish(key, with: .failure(.notConnected)) {}
        }
        peripherals = [:]
        discovery = [:]
        managerDelegate = nil
        self.manager = nil
    }

    var holdsGlobalPermission: Bool {
        CBManager.authorization == .allowedAlways
    }

    func startScan() {
        wantsScan = true
        guard let manager, manager.state == .poweredOn, !manager.isScanning else { return }
        manager.scanForPeripherals(
            withServices: [CBUUID.xrc(GATT.service)],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func stopScan() {
        wantsScan = false
        if let manager, manager.state == .poweredOn { manager.stopScan() }
    }

    func connect(_ id: UUID) {
        guard let manager, manager.state == .poweredOn else { return }
        let peripheral = peripherals[id] ?? manager.retrievePeripherals(withIdentifiers: [id]).first
        guard let peripheral else {
            // The system doesn't know this identifier (yet). The engine retries.
            onEvent?(.connectionFailed(id: id))
            return
        }
        peripherals[id] = peripheral
        peripheral.delegate = self
        if peripheral.state == .connected {
            discoverAttributes(of: peripheral)
        } else {
            manager.connect(peripheral, options: nil)
        }
    }

    func cancelConnection(_ id: UUID) {
        guard let peripheral = peripherals[id] else { return }
        discovery[id] = nil
        failAll(on: id, with: .notConnected)
        if let manager, manager.state == .poweredOn {
            manager.cancelPeripheralConnection(peripheral)
        }
    }

    func read(_ attribute: UUID, on id: UUID) async throws(XRCError) -> Data {
        let characteristic = try characteristic(attribute, on: id)
        return try await perform(OperationKey(peripheral: id, attribute: attribute, kind: .read)) {
            characteristic.service?.peripheral?.readValue(for: characteristic)
        }
    }

    func write(_ data: Data, to attribute: UUID, on id: UUID) async throws(XRCError) {
        let characteristic = try characteristic(attribute, on: id)
        _ = try await perform(OperationKey(peripheral: id, attribute: attribute, kind: .write)) {
            characteristic.service?.peripheral?.writeValue(data, for: characteristic, type: .withResponse)
        }
    }

    func maximumWriteLength(on id: UUID) -> Int {
        // The length that fits in one packet, so that acknowledged writes never become long (prepared) writes.
        peripherals[id]?.maximumWriteValueLength(for: .withoutResponse) ?? 20
    }

    func setNotifications(_ enabled: Bool, for attribute: UUID, on id: UUID) async throws(XRCError) {
        let characteristic = try characteristic(attribute, on: id)
        if characteristic.isNotifying == enabled { return }
        _ = try await perform(OperationKey(peripheral: id, attribute: attribute, kind: .notify)) {
            characteristic.service?.peripheral?.setNotifyValue(enabled, for: characteristic)
        }
    }

    // MARK: Operations

    private func characteristic(_ attribute: UUID, on id: UUID) throws(XRCError) -> CBCharacteristic {
        guard let peripheral = peripherals[id], peripheral.state == .connected else { throw .notConnected }
        let target = CBUUID.xrc(attribute)
        for service in peripheral.services ?? [] {
            if let found = service.characteristics?.first(where: { $0.uuid == target }) { return found }
        }
        throw .communicationFailed("attribute not found")
    }

    private func perform(_ key: OperationKey, start: () -> Void) async throws(XRCError) -> Data {
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Data, XRCError>, Never>) in
            let item = Pending(continuation: continuation)
            pending[key, default: []].append(item)
            start()
            Task { [weak self] in
                try? await Task.sleep(for: Self.operationTimeout)
                guard let self, self.finish(key, token: item.token, with: .failure(.timedOut)) else { return }
                // A late response could otherwise answer a later operation on the same attribute: drop the
                // connection instead; the engine reconnects.
                // cancelConnection fails the other pending operations at once.
                self.cancelConnection(key.peripheral)
            }
        }
        return try result.get()
    }

    /// Completes the oldest pending operation for `key`, or the one with `token`.
    @discardableResult
    private func finish(_ key: OperationKey, token: UUID? = nil, with result: Result<Data, XRCError>) -> Bool {
        guard var queue = pending[key], !queue.isEmpty else { return false }
        let index = token.flatMap { t in queue.firstIndex { $0.token == t } } ?? (token == nil ? 0 : nil)
        guard let index else { return false }
        let item = queue.remove(at: index)
        pending[key] = queue.isEmpty ? nil : queue
        item.continuation.resume(returning: result)
        return true
    }

    private func failAll(on id: UUID, with error: XRCError) {
        for key in pending.keys where key.peripheral == id {
            while finish(key, with: .failure(error)) {}
        }
    }

    // MARK: Discovery

    private func discoverAttributes(of peripheral: CBPeripheral) {
        discovery[peripheral.identifier] = Discovery()
        // Every service: the engine picks what it knows; maintenance may use the others.
        peripheral.discoverServices(nil)
    }

    private func servicesDiscovered(_ peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        guard discovery[id] != nil else { return }
        let services = peripheral.services ?? []
        guard error == nil, !services.isEmpty else {
            // The disconnection that follows is reported, and the engine retries.
            discovery[id] = nil
            manager?.cancelPeripheralConnection(peripheral)
            return
        }
        discovery[id]?.servicesLeft = services.count
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    private func characteristicsDiscovered(_ service: CBService, on peripheral: CBPeripheral) {
        let id = peripheral.identifier
        guard var state = discovery[id] else { return }
        for characteristic in service.characteristics ?? [] {
            state.attributes.insert(characteristic.uuid.foundationUUID)
        }
        state.servicesLeft -= 1
        if state.servicesLeft > 0 {
            discovery[id] = state
            return
        }
        discovery[id] = nil
        onEvent?(.connected(id: id, attributes: state.attributes))
    }

    // MARK: Errors

    private static func map(_ error: Error) -> XRCError {
        let error = error as NSError
        if error.domain == CBATTErrorDomain {
            switch error.code {
            case 0x80: return .busy
            case 0x81: return .invalidArgument("rejected by the remote")
            case 0x82: return .communicationFailed("not permitted")
            default: return .communicationFailed("ATT error \(error.code)")
            }
        }
        if error.domain == CBErrorDomain {
            return .communicationFailed("Bluetooth error \(error.code)")
        }
        return .communicationFailed("\(error.domain) \(error.code)")
    }

    private static func availability(of manager: CBCentralManager) -> XRCAvailability? {
        switch manager.state {
        case .poweredOn: .poweredOn
        case .poweredOff, .resetting: .poweredOff
        case .unauthorized: .unauthorized
        case .unsupported: .unsupported
        case .unknown: nil
        @unknown default: .poweredOff
        }
    }
}

// MARK: Central manager delegate

extension CoreBluetoothCentral {
    /// The delegate for a manager created with a restore identifier (`restoring`) or without.
    static func makeManagerDelegate(restoring: Bool) -> CentralManagerDelegate {
        restoring ? RestoringCentralManagerDelegate() : CentralManagerDelegate()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard let value = Self.availability(of: central) else { return }
        if value != .poweredOn {
            // Core Bluetooth invalidates every connection; pending operations will never complete.
            for id in peripherals.keys { failAll(on: id, with: .bluetoothUnavailable(value)) }
            discovery = [:]
            // Core Bluetooth invalidates its peripheral objects: retrieve them again once powered on.
            peripherals = [:]
        }
        onEvent?(.availabilityChanged(value))
        if value == .poweredOn, wantsScan { startScan() }
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        for peripheral in restored {
            peripherals[peripheral.identifier] = peripheral
            peripheral.delegate = self
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let rssi = RSSI.intValue
        guard rssi != 127 else { return }   // 127: value unavailable
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "XRC"
        let serviceData = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]
        let marker = serviceData?[CBUUID.xrc(GATT.service)]?.first ?? 0
        onEvent?(.discovered(id: peripheral.identifier, name: name,
                             isButtonHeld: marker & GATT.buttonHeldMarker != 0, signalStrength: rssi))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        discoverAttributes(of: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        onEvent?(.connectionFailed(id: peripheral.identifier))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let id = peripheral.identifier
        discovery[id] = nil
        failAll(on: id, with: .notConnected)
        onEvent?(.disconnected(id: id))
    }
}

/// Forwards the manager's callbacks to its ``CoreBluetoothCentral``. The manager delivers them on the main
/// queue (`queue: nil`). Doesn't implement `centralManager(_:willRestoreState:)`: see
/// ``RestoringCentralManagerDelegate``.
@MainActor
class CentralManagerDelegate: NSObject, @preconcurrency CBCentralManagerDelegate {
    weak var owner: CoreBluetoothCentral?

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        owner?.centralManagerDidUpdateState(central)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        owner?.centralManager(central, didDiscover: peripheral, advertisementData: advertisementData, rssi: RSSI)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        owner?.centralManager(central, didConnect: peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        owner?.centralManager(central, didFailToConnect: peripheral, error: error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        owner?.centralManager(central, didDisconnectPeripheral: peripheral, error: error)
    }
}

/// The delegate of a manager created with a restore identifier: it also receives the restored state.
@MainActor
final class RestoringCentralManagerDelegate: CentralManagerDelegate {
    @objc func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        owner?.centralManager(central, willRestoreState: dict)
    }
}

extension CoreBluetoothCentral: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        servicesDiscovered(peripheral, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        characteristicsDiscovered(service, on: peripheral)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let receivedAt = ContinuousClock.now
        let id = peripheral.identifier
        let attribute = characteristic.uuid.foundationUUID
        let key = OperationKey(peripheral: id, attribute: attribute, kind: .read)
        if let error {
            finish(key, with: .failure(Self.map(error)))
            return
        }
        let value = characteristic.value ?? Data()
        // A value delivered while a read is pending answers the read. A notification that arrives at that
        // moment answers it too; for the button, the sequence number then discards the duplicate.
        if finish(key, with: .success(value)) { return }
        onEvent?(.valueUpdated(id: id, attribute: attribute, value: value, receivedAt: receivedAt))
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        let key = OperationKey(peripheral: peripheral.identifier, attribute: characteristic.uuid.foundationUUID, kind: .write)
        finish(key, with: error.map { .failure(Self.map($0)) } ?? .success(Data()))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let key = OperationKey(peripheral: peripheral.identifier, attribute: characteristic.uuid.foundationUUID, kind: .notify)
        finish(key, with: error.map { .failure(Self.map($0)) } ?? .success(Data()))
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        // The remote changed its attributes (for example after a firmware update): reconnect cleanly.
        manager?.cancelPeripheralConnection(peripheral)
    }
}

extension CBUUID {
    /// The Core Bluetooth form of `uuid`: short for Bluetooth SIG identifiers, so that it matches what
    /// discovery reports.
    static func xrc(_ uuid: UUID) -> CBUUID {
        let text = uuid.uuidString
        if text.hasPrefix("0000"), text.hasSuffix("-0000-1000-8000-00805F9B34FB") {
            return CBUUID(string: String(text.dropFirst(4).prefix(4)))
        }
        return CBUUID(nsuuid: uuid)
    }

    /// The 128-bit form, also for 16- and 32-bit Bluetooth SIG identifiers.
    var foundationUUID: UUID {
        let bytes = [UInt8](data)
        switch bytes.count {
        case 2: return GATT.bluetoothBaseUUID(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case 4:
            let short = String(format: "%02X%02X%02X%02X", bytes[0], bytes[1], bytes[2], bytes[3])
            return UUID(uuidString: "\(short)-0000-1000-8000-00805F9B34FB")!
        default:
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        }
    }
}
