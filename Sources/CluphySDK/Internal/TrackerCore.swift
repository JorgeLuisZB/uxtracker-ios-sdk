import Foundation

/// The SDK's behaviour, independent of UIKit so it can be unit tested.
///
/// Threading: every state change and queue write runs on `stateRunner`, in call order; sending runs on
/// `uploadRunner`. Public calls capture their timestamp on the caller's thread and return immediately.
final class TrackerCore {
    static let maxNameLength = 200
    static let maxIdLength = 255
    static let maxEventBytes = 32 * 1024
    static let maxGroupTypes = 5
    static let activityPersistIntervalMillis: Int64 = 5_000

    private let config: CluphyConfig
    private let state: TrackerState
    private let queue: EventQueue
    private let uploader: Uploader
    private let contextProvider: ContextProvider
    private let stateRunner: TaskRunner
    private let uploadRunner: TaskRunner
    private let logger: Logger
    private let json: JsonValues

    private var lastActivityAt: Int64 = 0
    private var lastActivityPersistedAt: Int64 = 0
    /// Off while the person hasn't accepted: nothing is stored or recorded.
    private var recording = false
    /// The `from_background` of the opening that couldn't be recorded, while the app is still open.
    private var missedOpening: Bool?

    private let flagsLock = NSLock()
    private var flushPending = false
    // What the app reads. They change in the caller's thread, so they are right as soon as each call returns.
    private var optedOutFlag: Bool
    /// Nil while nothing has been stored.
    private var currentDistinctId: String?

    init(config: CluphyConfig, state: TrackerState, queue: EventQueue, uploader: Uploader,
         contextProvider: ContextProvider, stateRunner: TaskRunner, uploadRunner: TaskRunner, logger: Logger) {
        self.config = config
        self.state = state
        self.queue = queue
        self.uploader = uploader
        self.contextProvider = contextProvider
        self.stateRunner = stateRunner
        self.uploadRunner = uploadRunner
        self.logger = logger
        self.json = JsonValues(logger: logger)
        self.optedOutFlag = config.optOutByDefault
    }

    var isOptedOut: Bool { locked { optedOutFlag } }
    var distinctId: String? { locked { currentDistinctId } }

    func start(appInForeground: Bool, at: Int64) {
        let accepted = !(state.optedOut ?? config.optOutByDefault)
        locked {
            optedOutFlag = !accepted
            currentDistinctId = state.distinctId
        }
        let newAnonymousId = accepted ? createIdentity() : nil
        stateRunner.execute { [self] in
            lastActivityAt = state.lastActivityAt ?? 0
            if accepted { begin(at: at, newAnonymousId: newAnonymousId) } else { queue.clear() }
            if appInForeground { foreground(at: at, fromBackground: false) }
            scheduleTimer()
            requestFlush() // whatever the last run couldn't send
            logger.debug("Started: distinct_id=\(self.distinctId ?? "") queued=\(self.queue.count())")
        }
    }

    /// Returns the new anonymous id, or nil when there is an identity already.
    private func createIdentity() -> String? {
        locked {
            guard currentDistinctId == nil else { return nil }
            currentDistinctId = newId()
            return currentDistinctId
        }
    }

    /// `newAnonymousId` comes only the first time, which counts as the installation.
    private func begin(at: Int64, newAnonymousId: String?) {
        recording = true
        if let newAnonymousId = newAnonymousId { state.anonymousId = newAnonymousId }
        ensureSession(at: at)

        let current = contextProvider.appVersion()
        if config.trackAppLifecycle {
            if newAnonymousId != nil {
                enqueueTrack(name: "$app_installed", properties: [:], at: at)
            } else if state.lastAppVersion != nil, state.lastAppVersion != current.version || state.lastAppBuild != current.build {
                var previous: [String: Any] = [:]
                previous["previous_version"] = state.lastAppVersion
                previous["previous_build"] = state.lastAppBuild
                enqueueTrack(name: "$app_updated", properties: previous, at: at)
            }
        }
        state.lastAppVersion = current.version
        state.lastAppBuild = current.build
    }

    // MARK: Public API

    func track(_ name: String, properties: [String: Any]?, at: Int64) {
        let props = json.properties(properties, where: "properties")
        stateRunner.execute { [self] in
            guard recording, validName(name) else { return }
            enqueueTrack(name: name, properties: props, at: at)
        }
    }

    func screen(_ name: String, properties: [String: Any]?, at: Int64) {
        var props = json.properties(properties, where: "properties")
        stateRunner.execute { [self] in
            guard recording else { return }
            guard !name.isBlank else {
                logger.warn("screen ignored: the name is empty")
                return
            }
            props["$screen_name"] = name.cut(to: JsonValues.maxStringLength)
            enqueueTrack(name: "$screen", properties: props, at: at)
        }
    }

    func identify(_ userId: String, traits: [String: Any]?, at: Int64) {
        let traitsJson = json.properties(traits, where: "traits")
        let id = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = !id.isEmpty && id.length <= Self.maxIdLength
        // Visible to distinctId right away; the event itself is built in call order on the state queue.
        if valid && !isOptedOut { locked { currentDistinctId = id } }
        stateRunner.execute { [self] in
            guard recording else { return }
            guard valid else {
                logger.warn("identify ignored: userId must be 1..\(Self.maxIdLength) characters")
                return
            }
            let currentUser = state.userId
            if id == currentUser {
                if !traitsJson.isEmpty { enqueue(identifyEvent(anonymousId: nil, traits: traitsJson, at: at), at: at) }
                return
            }
            // anonymous_id only when coming from the anonymous state; switching users without reset() omits it.
            let anonymousId = currentUser == nil ? state.anonymousId : nil
            state.userId = id
            enqueue(identifyEvent(anonymousId: anonymousId, traits: traitsJson, at: at), at: at)
        }
    }

    func group(type groupType: String, key groupKey: String, traits: [String: Any]?, at: Int64) {
        let traitsJson = json.properties(traits, where: "traits")
        stateRunner.execute { [self] in
            guard recording else { return }
            guard groupType.range(of: "^[a-z][a-z0-9_]{0,49}$", options: .regularExpression) != nil else {
                logger.warn("group ignored: groupType '\(groupType)' must match ^[a-z][a-z0-9_]{0,49}$")
                return
            }
            guard !groupKey.isEmpty, groupKey.length <= Self.maxIdLength else {
                logger.warn("group ignored: groupKey must be 1..\(Self.maxIdLength) characters")
                return
            }
            var groups = state.groups
            if groups[groupType] == nil && groups.count >= Self.maxGroupTypes {
                logger.warn("group ignored: at most \(Self.maxGroupTypes) group types")
                return
            }
            groups[groupType] = groupKey
            state.groups = groups
            var event = baseEvent(type: "group", at: at)
            event["group_type"] = groupType
            event["group_key"] = groupKey
            if !traitsJson.isEmpty { event["traits"] = traitsJson }
            enqueue(event, at: at)
        }
    }

    func unsetGroup(_ groupType: String) {
        stateRunner.execute { [self] in
            var groups = state.groups
            groups.removeValue(forKey: groupType)
            state.groups = groups
        }
    }

    func register(_ properties: [String: Any]) {
        let props = json.properties(properties, where: "super properties")
        stateRunner.execute { [self] in
            guard recording else { return }
            state.superProperties = state.superProperties.merging(props) { _, new in new }
        }
    }

    func unregister(_ key: String) {
        stateRunner.execute { [self] in
            var props = state.superProperties
            props.removeValue(forKey: key)
            state.superProperties = props
        }
    }

    /// New anonymous id and session; queued events keep the identity they were created with.
    func reset(at: Int64) {
        guard distinctId != nil else { return }
        let newAnonymousId = newId()
        locked { currentDistinctId = newAnonymousId }
        stateRunner.execute { [self] in
            state.anonymousId = newAnonymousId
            state.userId = nil
            state.superProperties = [:]
            state.groups = [:]
            if recording { newSession(at: at) } else { state.sessionId = nil }
        }
    }

    func optOut() {
        locked { optedOutFlag = true }
        stateRunner.execute { [self] in
            recording = false
            state.optedOut = true
            queue.clear()
        }
    }

    func optIn(at: Int64) {
        let newAnonymousId = createIdentity()
        locked { optedOutFlag = false }
        stateRunner.execute { [self] in
            state.optedOut = false
            guard !recording else { return }
            begin(at: at, newAnonymousId: newAnonymousId)
            // The app is still open since before the person accepted.
            if let fromBackground = missedOpening { recordOpening(at: at, fromBackground: fromBackground) }
        }
    }

    /// Runs after every call made before it, then sends; `completion` runs once the queue has been attempted.
    func flush(completion: (() -> Void)?) {
        stateRunner.execute { [self] in
            uploadRunner.execute { [self] in
                uploader.flush()
                completion?()
            }
        }
    }

    // MARK: App lifecycle

    /// `fromBackground` is false the first time the app becomes visible in this process.
    func onForeground(at: Int64, fromBackground: Bool) {
        stateRunner.execute { [self] in foreground(at: at, fromBackground: fromBackground) }
    }

    func onBackground(at: Int64) {
        stateRunner.execute { [self] in
            missedOpening = nil
            guard recording else { return }
            if config.trackAppLifecycle {
                enqueueTrack(name: "$app_backgrounded", properties: [:], at: at)
            }
            lastActivityAt = at
            persistActivity(at: at, force: true)
            requestFlush()
        }
    }

    private func foreground(at: Int64, fromBackground: Bool) {
        guard recording else {
            missedOpening = fromBackground
            return
        }
        ensureSession(at: at)
        recordOpening(at: at, fromBackground: fromBackground)
    }

    private func recordOpening(at: Int64, fromBackground: Bool) {
        missedOpening = nil
        if config.trackAppLifecycle {
            enqueueTrack(name: "$app_opened", properties: ["from_background": fromBackground], at: at)
        }
        requestFlush()
    }

    // MARK: Sessions

    private func ensureSession(at: Int64) {
        // In both directions, because the phone's clock can be changed.
        let expired = lastActivityAt == 0 || abs(at - lastActivityAt) > Int64(config.sessionTimeoutSeconds) * 1000
        if state.sessionId == nil || expired { newSession(at: at) }
    }

    private func newSession(at: Int64) {
        state.sessionId = newId()
        lastActivityAt = at
        persistActivity(at: at, force: true)
        logger.debug("New session \(self.state.sessionId ?? "")")
    }

    private func persistActivity(at: Int64, force: Bool) {
        if force || at - lastActivityPersistedAt >= Self.activityPersistIntervalMillis {
            state.lastActivityAt = lastActivityAt
            lastActivityPersistedAt = at
        }
    }

    // MARK: Events

    private func enqueueTrack(name: String, properties: [String: Any], at: Int64) {
        var event = baseEvent(type: "track", at: at)
        event["name"] = name
        event["properties"] = state.superProperties.merging(properties) { _, new in new }
        let groups = state.groups
        if !groups.isEmpty { event["groups"] = groups }
        enqueue(event, at: at)
    }

    private func identifyEvent(anonymousId: String?, traits: [String: Any], at: Int64) -> [String: Any] {
        var event = baseEvent(type: "identify", at: at)
        if let anonymousId = anonymousId { event["anonymous_id"] = anonymousId }
        if !traits.isEmpty { event["traits"] = traits }
        return event
    }

    private func baseEvent(type: String, at: Int64) -> [String: Any] {
        [
            "event_id": newId(),
            "type": type,
            "distinct_id": state.distinctId ?? "",
            "timestamp": Iso8601.format(millis: at),
            "session_id": state.sessionId ?? newId(),
            "context": contextProvider.context(),
        ]
    }

    private func enqueue(_ event: [String: Any], at: Int64) {
        guard let body = Json.string(event) else {
            logger.warn("Event dropped: it couldn't be serialized")
            return
        }
        guard body.utf8.count <= Self.maxEventBytes else {
            logger.warn("Event dropped: larger than \(Self.maxEventBytes / 1024) KB")
            return
        }
        queue.add(body)
        let dropped = queue.trim(to: config.maxQueueSize)
        if dropped > 0 { logger.warn("Queue full; dropped the \(dropped) oldest events") }
        lastActivityAt = max(lastActivityAt, at)
        persistActivity(at: at, force: false)
        logger.debug("Queued \(event["type"] ?? "") \(event["name"] ?? "")")
        if queue.count() >= config.flushAt { requestFlush() }
    }

    private func validName(_ name: String) -> Bool {
        guard !name.isBlank, name.length <= Self.maxNameLength else {
            logger.warn("track ignored: the name is empty or longer than \(Self.maxNameLength) characters")
            return false
        }
        if name.hasPrefix("$") {
            logger.warn("track ignored: names starting with $ are reserved (\(name))")
            return false
        }
        return true
    }

    private func requestFlush() {
        let shouldSchedule: Bool = locked {
            if flushPending { return false }
            flushPending = true
            return true
        }
        guard shouldSchedule else { return }
        uploadRunner.execute { [self] in
            locked { flushPending = false }
            uploader.flush()
        }
    }

    private func scheduleTimer() {
        uploadRunner.schedule(afterMillis: Int64(config.flushIntervalSeconds) * 1000) { [weak self] in
            self?.uploader.flush()
            self?.scheduleTimer()
        }
    }

    private func newId() -> String { UUID().uuidString.lowercased() }

    private func locked<T>(_ work: () -> T) -> T {
        flagsLock.lock()
        defer { flagsLock.unlock() }
        return work()
    }
}
