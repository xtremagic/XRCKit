import Foundation

@MainActor
final class UserDefaultsSelectionStore: XRCSelectionStore {
    private struct Stored: Codable {
        var id: UUID
        var name: String
    }

    private let defaults: UserDefaults
    private let key = "XRCKit.selection.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var selection: XRCRemoteIdentity? {
        get {
            guard let data = defaults.data(forKey: key),
                  let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
            return XRCRemoteIdentity(id: stored.id, name: stored.name)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(Stored(id: newValue.id, name: newValue.name)) {
                defaults.set(data, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }
}
