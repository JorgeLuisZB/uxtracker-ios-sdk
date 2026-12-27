import XCTest
@testable import UxTrackerSDK

final class UploaderTests: XCTestCase {
    private let clock = FakeClock()
    private lazy var runner = ManualRunner(clock: clock)
    private let queue = InMemoryEventQueue()
    private let transport = FakeTransport()
    private let context = FakeContextProvider()
    private let logger = RecordingLogger()
    private lazy var uploader = Uploader(
        batchURL: URL(string: "https://ingest.test/v1/batch")!, writeKey: "uxt_pk_test_mx_key",
        library: LibraryInfo(name: "uxtracker-flutter", version: "1.0.0", core: "uxtracker-ios/1.0.0"),
        queue: queue, transport: transport, contextProvider: context, clock: clock, runner: runner, logger: logger,
        random: { 0.5 })

    private func enqueue(_ count: Int, size: Int = 10) {
        (0..<count).forEach { queue.add("{\"event_id\":\"\($0)\",\"pad\":\"\(String(repeating: "x", count: size))\"}") }
    }

    private func error(_ code: String) -> String { "{\"error\":{\"code\":\"\(code)\",\"message\":\"x\"}}" }

    func testSendsInBatchesOfAtMostOneHundredWithHeaders() {
        enqueue(230)
        uploader.flush()

        XCTAssertEqual(transport.requests.indices.map { transport.events($0).count }, [100, 100, 30])
        XCTAssertEqual(queue.count(), 0)
        let request = transport.requests[0]
        XCTAssertEqual(request.headers["X-UxTracker-Key"], "uxt_pk_test_mx_key")
        XCTAssertEqual(request.headers["X-UxTracker-Library"], "uxtracker-flutter/1.0.0")
        XCTAssertTrue((request.body["sent_at"] as? String)?.hasSuffix("Z") == true)
    }

    func testKeepsBatchesUnderTheBodyLimit() {
        enqueue(60, size: 30_000)
        uploader.flush()
        XCTAssertGreaterThanOrEqual(transport.requests.count, 2)
        XCTAssertEqual(queue.count(), 0)
    }

    func testServerErrorsKeepEventsAndBackOff() {
        enqueue(3)
        transport.respond(503)
        uploader.flush()

        XCTAssertEqual(queue.count(), 3)
        XCTAssertEqual(runner.nextDelay, 1_000) // random 0.5 × 2 s
        runner.advance(1_000)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(queue.count(), 0)
    }

    func testRetriesRefreshSentAt() {
        enqueue(1)
        transport.failWithNetworkError()
        uploader.flush()
        runner.advance(5_000)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertNotEqual(transport.requests[0].body["sent_at"] as? String, transport.requests[1].body["sent_at"] as? String)
    }

    func testBackoffIsCappedAtFiveMinutes() {
        enqueue(1)
        for _ in 0..<20 {
            transport.respond(500)
            uploader.flush()
            runner.advance(runner.nextDelay ?? 0)
        }
        transport.respond(500)
        uploader.flush()
        XCTAssertLessThanOrEqual(runner.nextDelay ?? 0, 300_000)
    }

    func testRateLimitedWaitsForRetryAfter() {
        enqueue(2)
        transport.respond(429, retryAfter: 30)
        uploader.flush()
        runner.advance(29_000)
        XCTAssertEqual(transport.requests.count, 1)
        runner.advance(1_000)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(queue.count(), 0)
    }

    func testAnInvalidKeyStopsSendingButKeepsEvents() {
        enqueue(2)
        transport.respond(401, body: "{\"error\":{\"code\":\"invalid_write_key\"}}")
        uploader.flush()
        uploader.flush()
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(queue.count(), 2)
        XCTAssertTrue(uploader.isDisabled)
        XCTAssertEqual(logger.errors.count, 1)
    }

    func testTooLargeSplitsTheBatchAndDropsASingleEvent() {
        enqueue(4)
        (0..<3).forEach { _ in transport.respond(413, body: error("payload_too_large")) }
        uploader.flush()
        XCTAssertEqual(transport.requests.indices.map { transport.events($0).count }, [4, 2, 1, 1, 2])
        XCTAssertEqual(queue.count(), 0)
    }

    func testMalformedBatchesAreDroppedAndRejectionsLogged() {
        enqueue(2)
        transport.respond(400, body: error("malformed_batch"))
        uploader.flush()
        XCTAssertEqual(queue.count(), 0)

        enqueue(1)
        transport.respond(200, body: "{\"accepted\":0,\"rejected\":[{\"index\":0,\"event_id\":\"0\",\"code\":\"invalid_name\",\"message\":\"x\"}]}")
        uploader.flush()
        XCTAssertTrue(logger.warnings.last?.contains("invalid_name") == true)
    }

    func testAnswersThatAreNotFromUxTrackerKeepTheEvents() {
        let page = "<html><body>Sign in to the Wi-Fi</body></html>"
        let answers: [(status: Int, body: String?)] = [
            (200, page), (200, nil), (200, ""), (200, "{}"), (200, "[]"), (200, "{\"accepted\":\"yes\"}"),
            (204, nil), (302, nil), (400, page), (401, page), (403, page), (404, page), (405, nil), (415, "{\"error\":\"nope\"}"),
            (404, error("not_found")),
        ]
        enqueue(2)
        answers.forEach { transport.respond($0.status, body: $0.body) }
        uploader.flush()

        for (index, answer) in answers.enumerated() {
            XCTAssertEqual(transport.requests.count, index + 1, "\(answer)")
            XCTAssertEqual(queue.count(), 2, "\(answer)")
            runner.advance(300_000)
        }
        XCTAssertFalse(uploader.isDisabled)
        XCTAssertEqual(queue.count(), 0)
    }

    func testAWrongServerUrlIsLoggedOnceNotOnEveryRetry() {
        enqueue(1)
        (0..<3).forEach { _ in transport.respond(404, body: "<h1>Not found</h1>") }
        uploader.flush()
        (0..<2).forEach { _ in runner.advance(300_000) }

        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(logger.errors.count, 1)
        XCTAssertTrue(logger.errors[0].contains("https://ingest.test/v1/batch"))

        runner.advance(300_000)
        XCTAssertEqual(queue.count(), 0)
    }

    func testAProxyThatRefusesTheSizeNeverDropsTheEvent() {
        enqueue(2)
        (0..<2).forEach { _ in transport.respond(413, body: "<html>Request Entity Too Large</html>") }
        uploader.flush()

        XCTAssertEqual(transport.requests.indices.map { transport.events($0).count }, [2, 1])
        XCTAssertEqual(queue.count(), 2)
        runner.advance(300_000)
        XCTAssertEqual(queue.count(), 0)
    }

    func testAStrangeRetryAfterNeitherLoopsNorStopsSendingForever() {
        for (retryAfter, wait) in [(Int64(-5), Int64(1_000)), (0, 1_000), (Int64.max, 3_600_000)] {
            enqueue(1)
            transport.respond(429, retryAfter: retryAfter)
            uploader.flush()

            XCTAssertEqual(runner.nextDelay, wait)
            runner.advance(wait)
            XCTAssertEqual(queue.count(), 0)
        }
    }

    func testDoesNotSendWhileOffline() {
        enqueue(1)
        context.online = false
        uploader.flush()
        XCTAssertTrue(transport.requests.isEmpty)
    }
}
