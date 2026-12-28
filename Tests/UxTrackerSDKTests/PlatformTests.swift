import Compression
import XCTest
@testable import UxTrackerSDK

final class PlatformTests: XCTestCase {

    func testSQLiteQueueIsFifoAndSurvivesReopening() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let logger = RecordingLogger()
        do {
            let queue = try XCTUnwrap(SQLiteEventQueue(directory: directory, logger: logger))
            (1...5).forEach { queue.add("{\"n\":\($0)}") }
        }
        let reopened = try XCTUnwrap(SQLiteEventQueue(directory: directory, logger: logger))
        let firstTwo = reopened.peek(limit: 2)
        XCTAssertEqual(firstTwo.map(\.json), ["{\"n\":1}", "{\"n\":2}"])
        reopened.remove(ids: firstTwo.map(\.id))
        XCTAssertEqual(reopened.count(), 3)
        XCTAssertEqual(reopened.trim(to: 2), 1)
        XCTAssertEqual(reopened.peek(limit: 10).map(\.json), ["{\"n\":4}", "{\"n\":5}"])
        reopened.clear()
        XCTAssertEqual(reopened.count(), 0)
        XCTAssertTrue(logger.errors.isEmpty)
    }

    func testUserDefaultsStoreRoundTrips() {
        let defaults = UserDefaults(suiteName: "uxtracker-tests-\(UUID().uuidString)")!
        let store = UserDefaultsStore(defaults: defaults)
        store.set("k", "v")
        store.set("n", Int64(42))
        XCTAssertEqual(UserDefaultsStore(defaults: defaults).string("k"), "v")
        XCTAssertEqual(UserDefaultsStore(defaults: defaults).int64("n"), 42)
        store.set("k", nil as String?)
        XCTAssertNil(store.string("k"))
    }

    func testGzipIsValid() throws {
        XCTAssertEqual(Gzip.crc32(Data("123456789".utf8)), 0xCBF43926)

        let original = Data(String(repeating: "{\"event\":\"Order completed\"}", count: 200).utf8)
        let gzipped = try XCTUnwrap(Gzip.compress(original))
        XCTAssertEqual(Array(gzipped.prefix(3)), [0x1f, 0x8b, 0x08])
        XCTAssertLessThan(gzipped.count, original.count)

        // Inflate the DEFLATE payload and check the trailer.
        let deflate = gzipped.subdata(in: 10..<(gzipped.count - 8))
        var inflated = Data(count: original.count)
        let size = inflated.withUnsafeMutableBytes { destination in
            deflate.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, original.count,
                                          source.bindMemory(to: UInt8.self).baseAddress!, deflate.count, nil, COMPRESSION_ZLIB)
            }
        }
        XCTAssertEqual(inflated.prefix(size), original)
        let trailer = gzipped.suffix(8)
        XCTAssertEqual(trailer.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }, Gzip.crc32(original))
    }

    func testDeviceContextMatchesTheProtocol() {
        let provider = DeviceContextProvider(library: LibraryInfo(name: "uxtracker-flutter", version: "1.0.0", core: "uxtracker-ios/1.0.0"))
        let context = provider.context()
        let library = context["library"] as? [String: Any]
        XCTAssertEqual(library?["name"] as? String, "uxtracker-flutter")
        XCTAssertEqual(library?["core"] as? String, "uxtracker-ios/1.0.0")
        XCTAssertTrue(["iOS", "iPadOS"].contains((context["os"] as? [String: Any])?["name"] as? String ?? ""))
        XCTAssertEqual((context["device"] as? [String: Any])?["manufacturer"] as? String, "Apple")
        XCTAssertFalse(((context["device"] as? [String: Any])?["model"] as? String ?? "").isEmpty)
        XCTAssertNotNil(context["timezone"])
        XCTAssertNotNil(Json.string(context), "context must serialize")
    }

    func testStartingOutsideTheMainThreadNeverWaitsForIt() {
        let started = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            // Opted out, so the test stores and sends nothing.
            UxTracker.initialize(config: UxTrackerConfig(writeKey: "uxt_pk_test_mx_key", serverUrl: "https://ingest.test", optOutByDefault: true))
            started.signal()
        }
        // This is the main thread, and it is busy.
        XCTAssertEqual(started.wait(timeout: .now() + 5), .success)
        UxTracker.track("While starting")
    }
}
