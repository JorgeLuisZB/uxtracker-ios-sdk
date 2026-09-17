import XCTest
@testable import UxTrackerSDK

final class JsonValuesTests: XCTestCase {
    private let logger = RecordingLogger()
    private lazy var json = JsonValues(logger: logger)

    func testConvertsSupportedTypes() {
        let optional: String? = nil
        let result = json.properties([
            "text": "monday", "int": 3, "double": 1.5, "bool": true, "nsbool": NSNumber(value: false),
            "none": optional as Any, "list": [1, "a"], "map": ["k": "v"],
            "date": Date(timeIntervalSince1970: 0), "url": URL(string: "https://x.test")!,
        ], where: "properties")

        XCTAssertEqual(result["text"] as? String, "monday")
        XCTAssertEqual(result["int"] as? Int, 3)
        XCTAssertEqual(result["bool"] as? Bool, true)
        XCTAssertEqual(result["nsbool"] as? Bool, false)
        XCTAssertTrue(result["none"] is NSNull)
        XCTAssertEqual((result["map"] as? [String: Any])?["k"] as? String, "v")
        XCTAssertEqual(result["date"] as? String, "1970-01-01T00:00:00.000Z")
        XCTAssertEqual(result["url"] as? String, "https://x.test")
        XCTAssertNotNil(Json.string(result), "result must be serializable")
        // Booleans must serialize as true/false, not 1/0.
        XCTAssertTrue(Json.string(["b": result["bool"]!])!.contains("true"))
    }

    func testDropsWhatTheServerWouldReject() {
        let result = json.properties([
            "nan": Double.nan, "object": NSObject(), "": 1, "$plan": "pro", "$screen_name": "Dashboard",
        ], where: "properties")
        XCTAssertEqual(Set(result.keys), ["$screen_name"])
        XCTAssertEqual(logger.warnings.count, 4)
    }

    func testAllowsThreeLevelsOfNestingAndNoMore() {
        let allowed = json.properties(["a": ["b": [1]]], where: "properties")
        XCTAssertNotNil((allowed["a"] as? [String: Any])?["b"])

        // a → b → [0] is three levels; the dictionary under "c" would be a fourth.
        let tooDeep = json.properties(["a": ["b": [["c": ["d": 1]]]]], where: "properties")
        let item = (((tooDeep["a"] as? [String: Any])?["b"] as? [Any])?.first as? [String: Any])
        XCTAssertNotNil(item)
        XCTAssertNil(item?["c"])
    }

    func testTruncatesLongStringsAndCapsKeys() {
        XCTAssertEqual((json.properties(["note": String(repeating: "x", count: 10_000)], where: "p")["note"] as? String)?.count, JsonValues.maxStringLength)
        var many: [String: Any] = [:]
        (0..<300).forEach { many["p\($0)"] = $0 }
        XCTAssertEqual(json.properties(many, where: "p").count, JsonValues.maxProperties)
    }
}
