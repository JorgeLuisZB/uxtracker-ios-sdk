import Compression
import Foundation

struct HttpResponse {
    let status: Int
    let body: String?
    let retryAfterSeconds: Int64?
}

struct TransportError: Error {
    let message: String
}

protocol HttpTransport {
    /// Blocks until the response arrives. Throws on network failure.
    func post(url: URL, headers: [String: String], json: String) throws -> HttpResponse
}

/// URLSession with gzip bodies (§2). Called only from the upload queue, so blocking it is fine.
final class URLSessionTransport: NSObject, HttpTransport, URLSessionTaskDelegate {

    private let configuration: URLSessionConfiguration
    private lazy var session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

    /// `configuration` exists for tests (custom URLProtocol classes).
    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        self.configuration = configuration
    }

    func post(url: URL, headers: [String: String], json: String) throws -> HttpResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let raw = Data(json.utf8)
        if let gzipped = Gzip.compress(raw) {
            request.httpBody = gzipped
            request.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
        } else {
            request.httpBody = raw
        }
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }

        do {
            return try send(request)
        } catch let error as URLError where error.code == .networkConnectionLost {
            // A kept-alive connection the server had already closed. Retrying once is safe: the server
            // deduplicates events by event_id (§5.2).
            return try send(request)
        }
    }

    private func send(_ request: URLRequest) throws -> HttpResponse {
        let done = DispatchSemaphore(value: 0)
        var result: Result<HttpResponse, Error> = .failure(TransportError(message: "No response"))
        session.dataTask(with: request) { data, response, error in
            if let error = error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse {
                let retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
                result = .success(HttpResponse(status: http.statusCode, body: data.flatMap { String(data: $0, encoding: .utf8) }, retryAfterSeconds: retryAfter))
            }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }

    /// Never follow a redirect to another host (§2.3): report the 3xx instead.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// gzip = header + raw DEFLATE (Compression's ZLIB algorithm) + CRC-32 + size. No zlib module needed.
enum Gzip {
    static func compress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + data.count / 10 + 64
        var deflated = Data(count: capacity)
        let written = deflated.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                compression_encode_buffer(
                    destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                    source.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }

        var output = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        output.append(deflated.prefix(written))
        appendLittleEndian(&output, crc32(data))
        appendLittleEndian(&output, UInt32(truncatingIfNeeded: data.count))
        return output
    }

    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (0xEDB88320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    private static func appendLittleEndian(_ data: inout Data, _ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}
