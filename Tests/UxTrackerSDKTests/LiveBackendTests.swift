import XCTest
@testable import UxTrackerSDK

/// Sends real events through the public API to a running backend. Skipped unless configured, e.g.:
///
///     TEST_RUNNER_UXTRACKER_E2E_SERVER_URL=http://localhost:9001 TEST_RUNNER_UXTRACKER_E2E_WRITE_KEY=uxt_pk_test_mx_… \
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
        UxTracker.track("Order completed", properties: ["order_number": 1234, "total": 598.5, "tags": ["gift"], "vip": true])
        UxTracker.screen("Dashboard")
        UxTracker.identify("ios_e2e_user", traits: ["plan": "premium"])
        UxTracker.group("company", key: "company_417", traits: ["name": "Compañía Centro"])
        UxTracker.track("Invoice downloaded", properties: ["pages": 3])

        let done = expectation(description: "flushed")
        UxTracker.flush { done.fulfill() }
        wait(for: [done], timeout: 30)
        print("E2E distinct_id=\(UxTracker.distinctId ?? "")")
    }
}
