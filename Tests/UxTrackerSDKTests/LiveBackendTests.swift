import XCTest
@testable import UxTrackerSDK

/// Sends real events through the public API to a running backend. Skipped unless configured, e.g.:
///
///     TEST_RUNNER_UXTRACKER_E2E_SERVER_URL=http://localhost:7002 TEST_RUNNER_UXTRACKER_E2E_WRITE_KEY=uxt_pk_test_mx_… \
///       xcodebuild test -scheme UxTrackerSDK -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:UxTrackerSDKTests/LiveBackendTests
final class LiveBackendTests: XCTestCase {

    func testSendsEveryEventTypeToTheBackend() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let serverUrl = environment["UXTRACKER_E2E_SERVER_URL"], let writeKey = environment["UXTRACKER_E2E_WRITE_KEY"] else {
            throw XCTSkip("Live backend not configured")
        }

        UxTracker.track("Called before initialize", properties: ["buffered": true])
        UxTracker.initialize(config: UxTrackerConfig(writeKey: writeKey, serverUrl: serverUrl, debug: true))
        UxTracker.register(["app_theme": "dark"])
        UxTracker.track("Menu day selected", properties: ["day": "monday", "menu_id": 1234, "tags": ["vegan"], "vip": true])
        UxTracker.screen("Dashboard")
        UxTracker.identify("ios_e2e_user", traits: ["plan": "premium"])
        UxTracker.group("clinic", key: "clinic_417", traits: ["name": "Clínica Centro"])
        UxTracker.track("Plan day selected", properties: ["day": 3])

        let done = expectation(description: "flushed")
        UxTracker.flush { done.fulfill() }
        wait(for: [done], timeout: 30)
        print("E2E distinct_id=\(UxTracker.distinctId ?? "")")
    }
}
