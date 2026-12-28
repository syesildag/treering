import Foundation

/// User preferences. Tests pass their own store.
final class Settings {
    static let shared = Settings(.standard)
    static let changed = Notification.Name("TreeRingSettingsChanged")
    private let store: UserDefaults
    private func set(_ value: Any, _ key: String) { store.set(value, forKey: key); NotificationCenter.default.post(name: Self.changed, object: self) }
    init(_ store: UserDefaults) { self.store = store }

    var moveToTrash: Bool { get { store.bool(forKey: "moveToTrash") } set { set(newValue, "moveToTrash") } }
    var alwaysShowSmall: Bool { get { store.bool(forKey: "alwaysShowSmall") } set { set(newValue, "alwaysShowSmall") } }
    var notifyWhenDone: Bool {
        get { store.object(forKey: "notifyWhenDone") as? Bool ?? true }
        set { store.set(newValue, forKey: "notifyWhenDone") }
    }
    var starred: [String] { get { store.stringArray(forKey: "starred") ?? [] } set { store.set(newValue, forKey: "starred") } }

    func toggleStar(_ path: String) {
        if starred.contains(path) { starred.removeAll { $0 == path } } else { starred.append(path) }
    }
}
