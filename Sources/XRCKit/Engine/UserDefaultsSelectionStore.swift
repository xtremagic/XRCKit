import Foundation

@MainActor
final class UserDefaultsSelectionStore: XRCSelectionStore {
    /// One record per key. `disconnectedOnRequest` was added in 0.3: optional, so that records written by
    /// 0.1 and 0.2 still decode (as not disconnected), and 0.2 ignores it.
    private struct Stored: Codable {
        var id: UUID
        var name: String
        var disconnectedOnRequest: Bool?
    }

    private let defaults: UserDefaults
    private let key: String

    /// `selectionKey` nil: the app's single remote (`XRCKit.selection.v1`, as in 0.1).
    init(defaults: UserDefaults = .standard, selectionKey: String? = nil) {
        self.defaults = defaults
        self.key = selectionKey.map { "XRCKit.selection.v1.\($0)" } ?? "XRCKit.selection.v1"
    }

    private var stored: Stored? {
        get {
            guard let data = defaults.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(Stored.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    /// Setting a selection keeps the disconnection mark only if it is the same remote.
    var selection: XRCRemoteIdentity? {
        get { stored.map { XRCRemoteIdentity(id: $0.id, name: $0.name) } }
        set {
            guard let newValue else {
                stored = nil
                return
            }
            let current = stored
            let mark = current?.id == newValue.id ? current?.disconnectedOnRequest : nil
            stored = Stored(id: newValue.id, name: newValue.name, disconnectedOnRequest: mark)
        }
    }

    var isDisconnectedOnRequest: Bool {
        get { stored?.disconnectedOnRequest ?? false }
        set {
            guard var current = stored, (current.disconnectedOnRequest ?? false) != newValue else { return }
            current.disconnectedOnRequest = newValue ? true : nil
            stored = current
        }
    }
}
