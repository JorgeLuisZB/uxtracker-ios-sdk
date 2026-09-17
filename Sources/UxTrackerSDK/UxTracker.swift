import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// UxTracker iOS SDK. Initialize once, early in the app's launch:
///
/// ```swift
/// UxTracker.initialize(config: UxTrackerConfig(writeKey: writeKey, serverUrl: serverUrl))
/// UxTracker.track("Menu day selected", properties: ["day": "monday"])
/// ```
///
/// Every method returns immediately and never throws. Calls made before `initialize` are kept (up to 1,000)
/// and applied once it runs.
public enum UxTracker {

    /// The SDK version sent in `context.library`.
    public static let version = "1.0.0-beta.1"

    private static let libraryName = "uxtracker-ios"
    private static let maxPendingCalls = 1_000
    private static let lock = NSLock()
    private static var core: TrackerCore?
    private static var pending: [(TrackerCore) -> Void] = []
    private static var wrapper: (name: String, version: String)?
    #if canImport(UIKit)
    private static var lifecycle: LifecycleTracker?
    #endif

    /// Call from the main thread (it reads the application state once).
    public static func initialize(config: UxTrackerConfig) {
        let logger = OSLogger(debug: config.debug)
        if let problem = config.problem {
            logger.error("UxTracker not started: \(problem)")
            return
        }
        lock.lock()
        defer { lock.unlock() }
        guard core == nil else {
            logger.warn("UxTracker.initialize called more than once; ignoring")
            return
        }

        let library = wrapper.map { LibraryInfo(name: $0.name, version: $0.version, core: "\(libraryName)/\(version)") }
            ?? LibraryInfo(name: libraryName, version: version, core: nil)
        let contextProvider = DeviceContextProvider(library: library)
        let stateRunner = QueueTaskRunner(label: "com.wzagroup.uxtracker.state")
        let uploadRunner = QueueTaskRunner(label: "com.wzagroup.uxtracker.upload")
        let queue: EventQueue = SQLiteEventQueue(directory: SQLiteEventQueue.defaultDirectory(), logger: logger) ?? {
            logger.error("Using an in-memory queue: events won't survive the app being closed")
            return InMemoryEventQueue()
        }()
        let uploader = Uploader(
            batchURL: URL(string: config.serverUrl + "/v1/batch")!,
            writeKey: config.writeKey, library: library, queue: queue, transport: URLSessionTransport(),
            contextProvider: contextProvider, clock: SystemClock(), runner: uploadRunner, logger: logger)
        let newCore = TrackerCore(config: config, state: TrackerState(store: UserDefaultsStore()), queue: queue,
                                  uploader: uploader, contextProvider: contextProvider,
                                  stateRunner: stateRunner, uploadRunner: uploadRunner, logger: logger)

        var foreground = false
        #if canImport(UIKit)
        let tracker = LifecycleTracker(core: newCore, clock: SystemClock())
        foreground = Thread.isMainThread ? tracker.register() : DispatchQueue.main.sync { tracker.register() }
        lifecycle = tracker
        #endif
        newCore.start(appInForeground: foreground, at: SystemClock().nowMillis())

        pending.forEach { $0(newCore) }
        pending.removeAll()
        core = newCore
    }

    /// Records an action. Names starting with `$` are reserved.
    public static func track(_ name: String, properties: [String: Any]? = nil) {
        let at = SystemClock().nowMillis()
        call { $0.track(name, properties: properties, at: at) }
    }

    /// Records a screen view as `$screen` with `$screen_name`.
    public static func screen(_ name: String, properties: [String: Any]? = nil) {
        let at = SystemClock().nowMillis()
        call { $0.screen(name, properties: properties, at: at) }
    }

    /// Links this device to your app's user id (never an email or phone number) and sets profile traits.
    public static func identify(_ userId: String, traits: [String: Any]? = nil) {
        let at = SystemClock().nowMillis()
        call { $0.identify(userId, traits: traits, at: at) }
    }

    /// Puts the user in a group (company, team, clinic…); later events carry the membership.
    public static func group(_ groupType: String, key groupKey: String, traits: [String: Any]? = nil) {
        let at = SystemClock().nowMillis()
        call { $0.group(type: groupType, key: groupKey, traits: traits, at: at) }
    }

    public static func unsetGroup(_ groupType: String) {
        call { $0.unsetGroup(groupType) }
    }

    /// Super properties: added to every later event's properties, and kept across launches.
    public static func register(_ properties: [String: Any]) {
        call { $0.register(properties) }
    }

    public static func unregister(_ key: String) {
        call { $0.unregister(key) }
    }

    /// Call on logout: new anonymous id and session, super properties and groups cleared.
    public static func reset() {
        let at = SystemClock().nowMillis()
        call { $0.reset(at: at) }
    }

    /// Sends queued events now. `completion` runs on a background queue once they have been attempted.
    public static func flush(completion: (() -> Void)? = nil) {
        call { $0.flush(completion: completion) }
    }

    /// Stops all tracking and deletes queued events. Remembered across launches.
    public static func optOut() {
        call { $0.optOut() }
    }

    public static func optIn() {
        call { $0.optIn() }
    }

    public static var isOptedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return core?.isOptedOut ?? false
    }

    /// The current distinct id: the user id after `identify`, otherwise the anonymous id. Nil before initialization.
    public static var distinctId: String? {
        lock.lock()
        defer { lock.unlock() }
        return core?.distinctId
    }

    /// For SDK wrappers (Flutter, React Native): reports the wrapper as `context.library` with this SDK as
    /// `library.core` (§10.6). Must be called before `initialize`.
    public static func setWrapper(name: String, version: String) {
        lock.lock()
        defer { lock.unlock() }
        if core == nil { wrapper = (name, version) }
    }

    private static func call(_ action: @escaping (TrackerCore) -> Void) {
        lock.lock()
        if let ready = core {
            lock.unlock()
            action(ready)
            return
        }
        if pending.count < maxPendingCalls { pending.append(action) }
        lock.unlock()
    }
}
