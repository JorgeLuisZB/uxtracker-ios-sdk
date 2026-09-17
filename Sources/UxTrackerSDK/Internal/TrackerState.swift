import Foundation

/// Persisted identity, session and preferences (§7, §8, §9, §10.2). Accessed only on the state queue.
final class TrackerState {
    private let store: KeyValueStore

    init(store: KeyValueStore) {
        self.store = store
    }

    var anonymousId: String? {
        get { store.string("anonymous_id") }
        set { store.set("anonymous_id", newValue) }
    }

    var userId: String? {
        get { store.string("user_id") }
        set { store.set("user_id", newValue) }
    }

    var distinctId: String? { userId ?? anonymousId }

    var sessionId: String? {
        get { store.string("session_id") }
        set { store.set("session_id", newValue) }
    }

    var lastActivityAt: Int64? {
        get { store.int64("last_activity_at") }
        set { store.set("last_activity_at", newValue) }
    }

    var superProperties: [String: Any] {
        get { Json.object(store.string("super_properties")) ?? [:] }
        set { store.set("super_properties", Json.string(newValue)) }
    }

    var groups: [String: Any] {
        get { Json.object(store.string("groups")) ?? [:] }
        set { store.set("groups", Json.string(newValue)) }
    }

    /// nil until the app (or config) decides
    var optedOut: Bool? {
        get { store.string("opted_out").map { $0 == "true" } }
        set { store.set("opted_out", newValue.map { $0 ? "true" : "false" }) }
    }

    var lastAppVersion: String? {
        get { store.string("last_app_version") }
        set { store.set("last_app_version", newValue) }
    }

    var lastAppBuild: String? {
        get { store.string("last_app_build") }
        set { store.set("last_app_build", newValue) }
    }
}
