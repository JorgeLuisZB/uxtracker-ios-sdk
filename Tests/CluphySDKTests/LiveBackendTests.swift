import XCTest
@testable import CluphySDK

/// Sends real events through the public API to a running backend. Skipped unless configured, e.g.:
///
///     TEST_RUNNER_CLUPHY_E2E_SERVER_URL=http://localhost:9001 TEST_RUNNER_CLUPHY_E2E_WRITE_KEY=clu_pk_test_mx_… \
///       xcodebuild test -scheme CluphySDK -destination 'platform=iOS Simulator,name=iPhone 16' -only-testing:CluphySDKTests/LiveBackendTests
final class LiveBackendTests: XCTestCase {

    func testSendsEveryEventTypeToTheBackend() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let serverUrl = environment["CLUPHY_E2E_SERVER_URL"], let writeKey = environment["CLUPHY_E2E_WRITE_KEY"] else {
            throw XCTSkip("Live backend not configured")
        }

        Cluphy.track("Called before initialize", properties: ["buffered": true])
        Cluphy.initialize(config: CluphyConfig(writeKey: writeKey, serverUrl: serverUrl, debug: true))
        Cluphy.register(["app_theme": "dark"])
        Cluphy.track("Order completed", properties: ["order_number": 1234, "total": 598.5, "tags": ["gift"], "vip": true])
        Cluphy.screen("Dashboard")
        Cluphy.identify("ios_e2e_user", traits: ["plan": "premium"])
        Cluphy.group("company", key: "company_417", traits: ["name": "Compañía Centro"])
        Cluphy.track("Invoice downloaded", properties: ["pages": 3])

        let done = expectation(description: "flushed")
        Cluphy.flush { done.fulfill() }
        wait(for: [done], timeout: 30)
        print("E2E distinct_id=\(Cluphy.distinctId ?? "")")
    }
}
