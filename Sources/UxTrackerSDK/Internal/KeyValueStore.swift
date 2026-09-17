import Foundation

protocol KeyValueStore: AnyObject {
    func string(_ key: String) -> String?
    func set(_ key: String, _ value: String?)
    func int64(_ key: String) -> Int64?
    func set(_ key: String, _ value: Int64?)
}

final class UserDefaultsStore: KeyValueStore {
    private let defaults: UserDefaults
    private let prefix = "uxtracker."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func string(_ key: String) -> String? { defaults.string(forKey: prefix + key) }

    func set(_ key: String, _ value: String?) {
        if let value = value { defaults.set(value, forKey: prefix + key) } else { defaults.removeObject(forKey: prefix + key) }
    }

    func int64(_ key: String) -> Int64? {
        (defaults.object(forKey: prefix + key) as? NSNumber)?.int64Value
    }

    func set(_ key: String, _ value: Int64?) {
        if let value = value { defaults.set(NSNumber(value: value), forKey: prefix + key) } else { defaults.removeObject(forKey: prefix + key) }
    }
}

final class InMemoryStore: KeyValueStore {
    private var values: [String: Any] = [:]
    private let lock = NSLock()

    func string(_ key: String) -> String? { lock.lock(); defer { lock.unlock() }; return values[key] as? String }
    func set(_ key: String, _ value: String?) { lock.lock(); defer { lock.unlock() }; values[key] = value }
    func int64(_ key: String) -> Int64? { lock.lock(); defer { lock.unlock() }; return values[key] as? Int64 }
    func set(_ key: String, _ value: Int64?) { lock.lock(); defer { lock.unlock() }; values[key] = value }
}
