#if os(iOS) && canImport(AccessorySetupKit)
internal import AccessorySetupKit
internal import CoreBluetooth
import Foundation
import os
import UIKit

/// ``XRCPicker`` on AccessorySetupKit. The session is activated on first use.
@MainActor
final class AccessorySetupKitPicker: XRCPicker {
    var onKnownRemotes: (@MainActor ([XRCRemoteIdentity]) -> Void)?
    var onRemoval: (@MainActor (UUID) -> Void)?

    private var session: ASAccessorySession?
    private var isActive = false
    private var whenActive: [CheckedContinuation<Void, Never>] = []
    private var picking: CheckedContinuation<Result<XRCRemoteIdentity, XRCError>, Never>?
    private var added: XRCRemoteIdentity?
    /// `XRCConfiguration.isLoggingEnabled`: the system's errors are logged, never the remote's identifier.
    private let log: Logger?

    init(log: Logger? = nil) {
        self.log = log
    }

    func activate() {
        guard session == nil else { return }
        let session = ASAccessorySession()
        self.session = session
        session.activate(on: .main) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
    }

    /// Activates the session if needed and waits for it. False if the session was invalidated meanwhile.
    private func waitUntilActive() async -> Bool {
        activate()
        if !isActive { await withCheckedContinuation { whenActive.append($0) } }
        return isActive && session != nil
    }

    func pick() async throws(XRCError) -> XRCRemoteIdentity {
        guard await waitUntilActive(), let session else { throw .selectionFailed }
        guard picking == nil else { throw .busy }
        let descriptor = ASDiscoveryDescriptor()
        descriptor.bluetoothServiceUUID = CBUUID(nsuuid: GATT.service)
        let image = UIImage(systemName: "button.programmable") ?? UIImage()
        let item = ASPickerDisplayItem(name: "XRC", productImage: image, descriptor: descriptor)
        added = nil
        let result = await withCheckedContinuation { continuation in
            picking = continuation
            // The queue of this completion handler isn't documented: hop to the main actor.
            // The completion handler may run before showPicker returns: the picker refused to open.
            session.showPicker(for: [item]) { @Sendable [weak self] error in
                guard let error else { return }
                let mapped = Self.map(error)
                let summary = Self.describe(error)
                Task { @MainActor in
                    self?.log?.error("picker not shown: \(summary, privacy: .public)")
                    self?.finishPicking(.failure(mapped))
                }
            }
        }
        return try result.get()
    }

    func remove(_ id: UUID) async {
        guard await waitUntilActive(), let session, let accessory = session.accessories.first(where: { $0.bluetoothIdentifier == id }) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.removeAccessory(accessory) { @Sendable _ in continuation.resume() }
        }
    }

    private func handle(_ event: ASAccessoryEvent) {
        switch event.eventType {
        case .activated:
            isActive = true
            let waiting = whenActive
            whenActive = []
            waiting.forEach { $0.resume() }
            onKnownRemotes?(session?.accessories.compactMap(Self.identity) ?? [])
        case .accessoryAdded:
            added = event.accessory.flatMap(Self.identity)
        case .accessoryRemoved:
            if let id = event.accessory?.bluetoothIdentifier { onRemoval?(id) }
        case .pickerDidDismiss:
            if let added {
                finishPicking(.success(added))
            } else {
                finishPicking(.failure(.selectionCancelled))
            }
        case .pickerSetupFailed:
            log?.error("picker setup failed: \(event.error.map(Self.describe) ?? "no error", privacy: .public)")
            finishPicking(.failure(.selectionFailed))
        case .invalidated:
            log?.error("accessory session invalidated: \(event.error.map(Self.describe) ?? "no error", privacy: .public)")
            isActive = false
            session = nil
            let waiting = whenActive
            whenActive = []
            waiting.forEach { $0.resume() }
            finishPicking(.failure(.selectionFailed))
        default:
            break
        }
    }

    private func finishPicking(_ result: Result<XRCRemoteIdentity, XRCError>) {
        guard let picking else { return }
        self.picking = nil
        added = nil
        picking.resume(returning: result)
    }

    private static func identity(_ accessory: ASAccessory) -> XRCRemoteIdentity? {
        accessory.bluetoothIdentifier.map { XRCRemoteIdentity(id: $0, name: accessory.displayName) }
    }

    /// Domain, code and system description of an AccessorySetupKit error and of its underlying errors. These
    /// come from the system and name no accessory. Code 550 (`pickerRestricted`) has several causes, such as
    /// an app in the background or an active Bluetooth manager holding the global permission: the
    /// description tells them apart.
    nonisolated static func describe(_ error: Error) -> String {
        var parts: [String] = []
        var current: NSError? = error as NSError
        while let error = current, parts.count < 4 {
            var part = "\(error.domain) \(error.code)"
            if error.domain == ASErrorDomain, error.code == ASError.Code.pickerRestricted.rawValue {
                part += " (picker restricted)"
            }
            let detail = error.userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
            if !detail.isEmpty { part += ": \(detail)" }
            parts.append(part)
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " <- ")
    }

    nonisolated static func map(_ error: Error) -> XRCError {
        let error = error as NSError
        guard error.domain == ASErrorDomain else { return .selectionFailed }
        switch ASError.Code(rawValue: error.code) {
        case .userCancelled: return .selectionCancelled
        case .pickerAlreadyActive: return .busy
        case .userRestricted: return .bluetoothUnavailable(.unauthorized)
        default: return .selectionFailed
        }
    }
}
#endif
