import XCTest
@testable import CluphySDK

final class TrackerCoreTests: XCTestCase {
    private let clock = FakeClock()
    private lazy var runner = ManualRunner(clock: clock)
    private let store = InMemoryStore()
    private let queue = InMemoryEventQueue()
    private let transport = FakeTransport()
    /// Offline unless a test is about sending, so queued events stay inspectable.
    private let context = FakeContextProvider(online: false)
    private let logger = RecordingLogger()

    /// A state queue that hasn't run anything yet, as right after each call in a real app.
    private final class DeferredRunner: TaskRunner {
        private var tasks: [() -> Void] = []
        func execute(_ task: @escaping () -> Void) { tasks.append(task) }
        func schedule(afterMillis delay: Int64, _ task: @escaping () -> Void) {}
        func runAll() { while !tasks.isEmpty { tasks.removeFirst()() } }
    }

    private func core(_ config: CluphyConfig? = nil, stateRunner: TaskRunner? = nil) -> TrackerCore {
        let config = config ?? CluphyConfig(writeKey: "clu_pk_test_mx_key", serverUrl: "https://ingest.test", flushAt: 100)
        let uploader = Uploader(batchURL: URL(string: "https://ingest.test/v1/batch")!, writeKey: config.writeKey,
                                library: LibraryInfo(name: "cluphy-ios", version: "t", core: nil), queue: queue,
                                transport: transport, contextProvider: context, clock: clock, runner: runner, logger: logger)
        return TrackerCore(config: config, state: TrackerState(store: store), queue: queue, uploader: uploader,
                           contextProvider: context, stateRunner: stateRunner ?? runner, uploadRunner: runner, logger: logger)
    }

    private func config(lifecycle: Bool = false, flushAt: Int = 100, maxQueue: Int = 10_000, sessionTimeout: Int = 1_800, optOutByDefault: Bool = false) -> CluphyConfig {
        CluphyConfig(writeKey: "clu_pk_test_mx_key", serverUrl: "https://ingest.test", flushAt: flushAt, maxQueueSize: maxQueue,
                        sessionTimeoutSeconds: sessionTimeout, trackAppLifecycle: lifecycle, optOutByDefault: optOutByDefault)
    }

    private func queued() -> [[String: Any]] { queue.peek(limit: 1_000).compactMap { Json.object($0.json) } }
    private func sentNames() -> [String] { transport.requests.indices.flatMap { transport.events($0) }.compactMap { $0["name"] as? String } }
    private func names() -> [String] { queued().map { ($0["type"] as? String) == "track" ? $0["name"] as! String : $0["type"] as! String } }

    func testFirstLaunchSendsInstalledAndOpened() {
        core(config(lifecycle: true)).start(appInForeground: true, at: clock.now)
        XCTAssertEqual(names(), ["$app_installed", "$app_opened"])
        XCTAssertEqual((queued()[1]["properties"] as? [String: Any])?["from_background"] as? Bool, false)
    }

    func testAnUpdatedAppSendsUpdatedWithPreviousVersion() {
        core(config(lifecycle: true)).start(appInForeground: false, at: clock.now)
        queue.clear()
        context.version = AppVersion(version: "1.1.0", build: "2")
        core(config(lifecycle: true)).start(appInForeground: false, at: clock.now)

        let updated = queued().first!
        XCTAssertEqual(updated["name"] as? String, "$app_updated")
        XCTAssertEqual((updated["properties"] as? [String: Any])?["previous_version"] as? String, "1.0.0")
    }

    func testTrackBuildsASpecEvent() {
        let core = core(config())
        core.start(appInForeground: false, at: clock.now)
        core.register(["plan": "free", "app_theme": "dark"])
        core.track("Order completed", properties: ["total": 598.5, "plan": "pro"], at: clock.now)

        let event = queued().first!
        XCTAssertEqual(event["type"] as? String, "track")
        XCTAssertEqual((event["event_id"] as? String)?.count, 36)
        XCTAssertEqual(event["event_id"] as? String, (event["event_id"] as? String)?.lowercased())
        XCTAssertEqual(event["distinct_id"] as? String, core.distinctId)
        XCTAssertTrue((event["timestamp"] as? String)?.hasSuffix("Z") == true)
        let properties = event["properties"] as? [String: Any]
        XCTAssertEqual(properties?["plan"] as? String, "pro")
        XCTAssertEqual(properties?["app_theme"] as? String, "dark")
    }

    func testIdentifyLinksTheAnonymousIdOnceAndSwitchingUsersOmitsIt() {
        let core = core(config())
        core.start(appInForeground: false, at: clock.now)
        let anonymous = core.distinctId

        core.identify("user_1", traits: ["plan": "premium"], at: clock.now)
        core.track("After", properties: nil, at: clock.now)
        core.identify("user_1", traits: nil, at: clock.now)
        core.identify("user_2", traits: nil, at: clock.now)

        let events = queued()
        XCTAssertEqual(names(), ["identify", "After", "identify"])
        XCTAssertEqual(events[0]["distinct_id"] as? String, "user_1")
        XCTAssertEqual(events[0]["anonymous_id"] as? String, anonymous)
        XCTAssertEqual((events[0]["traits"] as? [String: Any])?["plan"] as? String, "premium")
        XCTAssertEqual(events[1]["distinct_id"] as? String, "user_1")
        XCTAssertNil(events[2]["anonymous_id"])
        XCTAssertEqual(core.distinctId, "user_2")
    }

    func testResetStartsANewAnonymousIdentityAndSession() {
        let core = core(config())
        core.start(appInForeground: false, at: clock.now)
        core.identify("user_1", traits: nil, at: clock.now)
        core.register(["plan": "pro"])
        core.group(type: "company", key: "c1", traits: nil, at: clock.now)
        core.track("Before", properties: nil, at: clock.now)
        let before = queued().last!

        core.reset(at: clock.now)
        core.track("After", properties: nil, at: clock.now)
        let after = queued().last!

        XCTAssertNotEqual(before["distinct_id"] as? String, after["distinct_id"] as? String)
        XCTAssertNotEqual(before["session_id"] as? String, after["session_id"] as? String)
        XCTAssertNil((after["properties"] as? [String: Any])?["plan"])
        XCTAssertNil(after["groups"])
        XCTAssertEqual(before["distinct_id"] as? String, "user_1")
    }

    func testGroupsAreAttachedToLaterTrackEvents() {
        let core = core(config())
        core.start(appInForeground: false, at: clock.now)
        core.group(type: "company", key: "company_417", traits: ["name": "Acme"], at: clock.now)
        core.track("Viewed", properties: nil, at: clock.now)
        core.unsetGroup("company")
        core.track("Viewed again", properties: nil, at: clock.now)
        core.group(type: "Company", key: "bad", traits: nil, at: clock.now)

        let events = queued()
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(events[0]["group_type"] as? String, "company")
        XCTAssertEqual((events[1]["groups"] as? [String: Any])?["company"] as? String, "company_417")
        XCTAssertNil(events[2]["groups"])
    }

    func testANewSessionStartsAfterTheTimeoutInBackground() {
        let core = core(config(sessionTimeout: 60))
        core.start(appInForeground: true, at: clock.now)
        core.track("A", properties: nil, at: clock.now)
        core.onBackground(at: clock.now)
        clock.now += 30_000
        core.onForeground(at: clock.now, fromBackground: true)
        core.track("B", properties: nil, at: clock.now)
        clock.now += 1_000
        core.onBackground(at: clock.now)
        clock.now += 61_000
        core.onForeground(at: clock.now, fromBackground: true)
        core.track("C", properties: nil, at: clock.now)

        let sessions = queued().map { $0["session_id"] as! String }
        XCTAssertEqual(sessions[0], sessions[1])
        XCTAssertNotEqual(sessions[1], sessions[2])
    }

    func testARelaunchWithinTheTimeoutKeepsTheSession() {
        let first = core(config())
        first.start(appInForeground: true, at: clock.now)
        first.track("A", properties: nil, at: clock.now)
        first.onBackground(at: clock.now)
        clock.now += 10_000
        let second = core(config())
        second.start(appInForeground: true, at: clock.now)
        second.track("B", properties: nil, at: clock.now)

        let sessions = queued().map { $0["session_id"] as! String }
        XCTAssertEqual(sessions[0], sessions[1])
    }

    func testAClockThatGoesBackStartsAnotherSession() {
        let core = core(config())
        core.start(appInForeground: true, at: clock.now)
        core.track("A", properties: nil, at: clock.now)
        core.onBackground(at: clock.now)
        clock.now -= 24 * 3_600_000
        core.onForeground(at: clock.now, fromBackground: true)
        core.track("B", properties: nil, at: clock.now)

        let sessions = queued().map { $0["session_id"] as! String }
        XCTAssertNotEqual(sessions[0], sessions[1])
    }

    func testOptOutDropsEverythingAndIsRemembered() {
        let core = core(config(lifecycle: true))
        core.start(appInForeground: false, at: clock.now)
        core.optOut()
        core.track("While out", properties: nil, at: clock.now)
        core.identify("user_1", traits: nil, at: clock.now)
        XCTAssertEqual(queue.count(), 0)

        let relaunched = self.core(config(lifecycle: true))
        relaunched.start(appInForeground: true, at: clock.now)
        XCTAssertTrue(relaunched.isOptedOut)
        XCTAssertEqual(queue.count(), 0)

        core.optIn(at: clock.now)
        core.track("Back", properties: nil, at: clock.now)
        XCTAssertEqual(names(), ["Back"])
    }

    func testNothingIsStoredBeforeThePersonAccepts() {
        queue.add("{}") // from an earlier version of the app that didn't ask
        let core = core(config(lifecycle: true, optOutByDefault: true))
        core.start(appInForeground: true, at: clock.now)
        core.track("Nope", properties: nil, at: clock.now)
        core.identify("user_1", traits: nil, at: clock.now)
        core.register(["plan": "pro"])
        core.group(type: "company", key: "c1", traits: nil, at: clock.now)
        core.reset(at: clock.now)
        core.onBackground(at: clock.now)

        XCTAssertEqual(queue.count(), 0)
        XCTAssertNil(core.distinctId)
        let state = TrackerState(store: store)
        XCTAssertEqual([state.distinctId, state.sessionId, state.lastAppVersion], [nil, nil, nil])
        XCTAssertNil(state.lastActivityAt)
        XCTAssertTrue(state.superProperties.isEmpty && state.groups.isEmpty)
    }

    func testAcceptingRecordsTheInstallationAndTheAppThatIsOpen() {
        let core = core(config(lifecycle: true, optOutByDefault: true))
        core.start(appInForeground: true, at: clock.now)
        core.optIn(at: clock.now)
        let accepted = core.distinctId
        core.optIn(at: clock.now)
        core.track("Order completed", properties: nil, at: clock.now)
        XCTAssertEqual(names(), ["$app_installed", "$app_opened", "Order completed"])
        XCTAssertEqual(Set(queued().map { $0["distinct_id"] as? String }), [accepted])

        queue.clear()
        self.core(config(lifecycle: true, optOutByDefault: true)).start(appInForeground: true, at: clock.now)
        XCTAssertEqual(names(), ["$app_opened"])
    }

    func testAcceptingAgainDoesNotCountTheSameOpeningTwice() {
        let core = core(config(lifecycle: true))
        core.start(appInForeground: true, at: clock.now)
        core.optOut()
        core.optIn(at: clock.now)
        XCTAssertEqual(queue.count(), 0)

        core.optOut()
        core.onBackground(at: clock.now)
        core.optIn(at: clock.now) // from a push, for example: the app isn't open
        XCTAssertEqual(queue.count(), 0)

        core.optOut()
        core.onForeground(at: clock.now, fromBackground: true)
        core.optIn(at: clock.now)
        XCTAssertEqual(names(), ["$app_opened"])
    }

    func testOptOutIsVisibleAtOnceAndIgnoresWhatComesAfter() {
        let late = DeferredRunner()
        let core = core(config(lifecycle: true), stateRunner: late)
        core.start(appInForeground: false, at: clock.now)
        core.track("Before", properties: nil, at: clock.now)
        let anonymous = core.distinctId

        core.optOut()
        XCTAssertTrue(core.isOptedOut)
        core.identify("user_1", traits: nil, at: clock.now)
        core.register(["plan": "pro"])
        core.track("While out", properties: nil, at: clock.now)
        XCTAssertEqual(core.distinctId, anonymous)
        core.optIn(at: clock.now)
        XCTAssertFalse(core.isOptedOut)
        core.track("Back", properties: nil, at: clock.now)

        late.runAll()
        XCTAssertEqual(names(), ["Back"])
        XCTAssertEqual(queued().first?["distinct_id"] as? String, anonymous)
        XCTAssertNil((queued().first?["properties"] as? [String: Any])?["plan"])
    }

    func testResettingWhileOptedOutForgetsThePersonToo() {
        let core = core(config())
        core.start(appInForeground: false, at: clock.now)
        let anonymous = core.distinctId
        core.identify("user_1", traits: nil, at: clock.now)
        core.optOut()
        core.reset(at: clock.now)
        core.optIn(at: clock.now)
        core.identify("user_2", traits: nil, at: clock.now)

        let linked = queued().first?["anonymous_id"] as? String
        XCTAssertNotNil(linked)
        XCTAssertNotEqual(linked, anonymous)
    }

    func testInvalidCallsAreIgnoredWithAWarning() {
        let core = core(config())
        core.start(appInForeground: false, at: clock.now)
        let big = String(repeating: "x", count: 8_000)
        core.track("", properties: nil, at: clock.now)
        core.track("   ", properties: nil, at: clock.now)
        core.screen(" ", properties: nil, at: clock.now)
        core.track("$purchase", properties: nil, at: clock.now)
        core.track("$screen", properties: nil, at: clock.now)
        core.track(String(repeating: "👍", count: 101), properties: nil, at: clock.now) // 202 for the server
        core.identify(String(repeating: "👍", count: 128), traits: nil, at: clock.now)
        core.track(String(repeating: "x", count: 201), properties: nil, at: clock.now)
        core.identify("  ", traits: nil, at: clock.now)
        core.track("Too big", properties: ["a": big, "b": big, "c": big, "d": big, "e": big], at: clock.now)

        XCTAssertEqual(queue.count(), 0)
        XCTAssertEqual(logger.warnings.count, 10)
    }

    func testTheQueueKeepsOnlyTheNewestEvents() {
        let core = core(config(maxQueue: 100))
        core.start(appInForeground: false, at: clock.now)
        (0..<105).forEach { core.track("e\($0)", properties: nil, at: clock.now) }
        XCTAssertEqual(queue.count(), 100)
        XCTAssertEqual(names().first, "e5")
    }

    func testReachingFlushAtAndTheTimerSend() {
        context.online = true
        let core = core(config(flushAt: 3))
        core.start(appInForeground: false, at: clock.now)
        (0..<3).forEach { core.track("e\($0)", properties: nil, at: clock.now) }
        XCTAssertEqual(transport.requests.count, 1)

        core.track("late", properties: nil, at: clock.now)
        XCTAssertEqual(queue.count(), 1)
        runner.advance(30_000)
        XCTAssertEqual(queue.count(), 0)
    }

    func testBackgroundingFlushesLifecycleEvents() {
        let core = core(config(lifecycle: true))
        core.start(appInForeground: true, at: clock.now)
        context.online = true
        core.onBackground(at: clock.now)

        XCTAssertEqual(queue.count(), 0)
        XCTAssertEqual(sentNames(), ["$app_installed", "$app_opened", "$app_backgrounded"])
    }

    func testOpeningTheAppSends() {
        context.online = true
        let core = core(config(lifecycle: true))
        core.start(appInForeground: false, at: clock.now)
        core.onForeground(at: clock.now, fromBackground: false)
        XCTAssertEqual(sentNames(), ["$app_installed", "$app_opened"])

        core.onBackground(at: clock.now)
        transport.requests.removeAll()
        core.onForeground(at: clock.now, fromBackground: true)
        XCTAssertEqual(sentNames(), ["$app_opened"])
    }

    func testAcceptingWhileTheAppIsOpenSends() {
        context.online = true
        let core = core(config(lifecycle: true, optOutByDefault: true))
        core.start(appInForeground: true, at: clock.now)
        XCTAssertEqual(transport.requests.count, 0)

        core.optIn(at: clock.now)
        XCTAssertEqual(sentNames(), ["$app_installed", "$app_opened"])
    }

    func testOpeningTheAppDoesNotSkipTheWaitAfterAnError() {
        context.online = true
        transport.respond(429, retryAfter: 60)
        let core = core(config(lifecycle: true))
        core.start(appInForeground: true, at: clock.now)
        core.onForeground(at: clock.now, fromBackground: true)
        XCTAssertEqual(transport.requests.count, 1)

        runner.advance(60_000)
        XCTAssertEqual(queue.count(), 0)
    }

    func testTheIdentityIsReadableAsSoonAsStartReturns() {
        let late = DeferredRunner()
        let core = core(config(), stateRunner: late)
        core.start(appInForeground: false, at: clock.now)
        let early = core.distinctId
        XCTAssertNotNil(early)

        late.runAll()
        XCTAssertEqual(TrackerState(store: store).anonymousId, early)
        store.set("opted_out", "true")
        let relaunched = self.core(config(), stateRunner: late)
        relaunched.start(appInForeground: false, at: clock.now)
        XCTAssertTrue(relaunched.isOptedOut)
    }
}
