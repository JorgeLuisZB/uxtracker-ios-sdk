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
        transport.respond(413)
        transport.respond(413)
        transport.respond(413)
        uploader.flush()
        XCTAssertEqual(transport.requests.indices.map { transport.events($0).count }, [4, 2, 1, 1, 2])
        XCTAssertEqual(queue.count(), 0)
    }

    func testMalformedBatchesAreDroppedAndRejectionsLogged() {
        enqueue(2)
        transport.respond(400)
        uploader.flush()
        XCTAssertEqual(queue.count(), 0)

        enqueue(1)
        transport.respond(200, body: "{\"accepted\":0,\"rejected\":[{\"index\":0,\"event_id\":\"0\",\"code\":\"invalid_name\",\"message\":\"x\"}]}")
        uploader.flush()
        XCTAssertTrue(logger.warnings.last?.contains("invalid_name") == true)
    }

    func testDoesNotSendWhileOffline() {
        enqueue(1)
        context.online = false
        uploader.flush()
        XCTAssertTrue(transport.requests.isEmpty)
    }
}
