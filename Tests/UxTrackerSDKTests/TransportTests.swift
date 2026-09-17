import XCTest
@testable import UxTrackerSDK

/// Captures requests and replies with a canned response.
final class StubProtocol: URLProtocol {
    static var status = 200
    static var headers: [String: String] = [:]
    static var body = Data()
    static var lastRequest: URLRequest?
    static var lastBody: Data?
    static var failNextRequests = 0
    static var requestCount = 0

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestCount += 1
        if Self.failNextRequests > 0 {
            Self.failNextRequests -= 1
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        Self.lastRequest = request
        Self.lastBody = request.httpBody ?? request.httpBodyStream.map { stream in
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            return data
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: "HTTP/1.1", headerFields: Self.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class TransportTests: XCTestCase {
    private func transport() -> URLSessionTransport {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSessionTransport(configuration: configuration)
    }

    func testPostsGzippedJsonWithHeaders() throws {
        StubProtocol.status = 200
        StubProtocol.headers = [:]
        StubProtocol.body = Data("{\"accepted\":1,\"rejected\":[]}".utf8)

        let response = try transport().post(url: URL(string: "https://ingest.test/v1/batch")!,
                                             headers: ["X-UxTracker-Key": "uxt_pk_test_mx_k"], json: "{\"events\":[]}")

        let request = try XCTUnwrap(StubProtocol.lastRequest)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Encoding"), "gzip")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-UxTracker-Key"), "uxt_pk_test_mx_k")
        XCTAssertEqual(Array(try XCTUnwrap(StubProtocol.lastBody).prefix(2)), [0x1f, 0x8b])
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.body, "{\"accepted\":1,\"rejected\":[]}")
    }

    func testReturnsErrorBodiesAndRetryAfter() throws {
        StubProtocol.status = 429
        StubProtocol.headers = ["Retry-After": "17"]
        StubProtocol.body = Data("{\"error\":{\"code\":\"rate_limited\"}}".utf8)

        let response = try transport().post(url: URL(string: "https://ingest.test/v1/batch")!, headers: [:], json: "{}")
        XCTAssertEqual(response.status, 429)
        XCTAssertEqual(response.retryAfterSeconds, 17)
        XCTAssertTrue(response.body?.contains("rate_limited") == true)
    }

    func testRetriesOnceWhenAKeptAliveConnectionWasAlreadyClosed() throws {
        StubProtocol.status = 200
        StubProtocol.headers = [:]
        StubProtocol.body = Data("{\"accepted\":1,\"rejected\":[]}".utf8)
        StubProtocol.requestCount = 0
        StubProtocol.failNextRequests = 1

        let response = try transport().post(url: URL(string: "https://ingest.test/v1/batch")!, headers: [:], json: "{}")

        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(StubProtocol.requestCount, 2)
    }

    func testOtherNetworkErrorsAreNotRetried() {
        StubProtocol.requestCount = 0
        StubProtocol.failNextRequests = 2
        XCTAssertThrowsError(try transport().post(url: URL(string: "https://ingest.test/v1/batch")!, headers: [:], json: "{}"))
        XCTAssertEqual(StubProtocol.requestCount, 2, "one retry, then the error reaches the uploader's backoff")
        StubProtocol.failNextRequests = 0
    }
}
