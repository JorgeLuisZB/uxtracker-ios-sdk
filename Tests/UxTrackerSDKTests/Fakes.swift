import Foundation
@testable import UxTrackerSDK

final class FakeClock: Clock {
    var now: Int64 = 1_758_000_000_000
    func nowMillis() -> Int64 { now }
}

/// Runs tasks inline; scheduled tasks run when `advance` reaches them.
final class ManualRunner: TaskRunner {
    private struct Scheduled { let at: Int64; let id: Int; let task: () -> Void }
    private let clock: FakeClock
    private var scheduled: [Scheduled] = []
    private var nextId = 0

    init(clock: FakeClock) { self.clock = clock }

    func execute(_ task: @escaping () -> Void) { task() }

    func schedule(afterMillis delay: Int64, _ task: @escaping () -> Void) {
        nextId += 1
        scheduled.append(Scheduled(at: clock.now + delay, id: nextId, task: task))
    }

    var scheduledCount: Int { scheduled.count }
    var nextDelay: Int64? { scheduled.map { $0.at - clock.now }.min() }

    func advance(_ millis: Int64) {
        clock.now += millis
        while let due = scheduled.filter({ $0.at <= clock.now }).min(by: { $0.at < $1.at }) {
            scheduled.removeAll { $0.id == due.id }
            due.task()
        }
    }
}

final class RecordingLogger: Logger {
    var warnings: [String] = []
    var errors: [String] = []
    func debug(_ message: @autoclosure () -> String) {}
    func warn(_ message: String) { warnings.append(message) }
    func error(_ message: String) { errors.append(message) }
}

final class FakeContextProvider: ContextProvider {
    var online: Bool
    var version: AppVersion

    init(online: Bool = true, version: AppVersion = AppVersion(version: "1.0.0", build: "1")) {
        self.online = online
        self.version = version
    }

    func context() -> [String: Any] {
        ["library": ["name": "uxtracker-ios", "version": "test"], "os": ["name": "iOS", "version": "18.5"]]
    }
    func appVersion() -> AppVersion { version }
    func isOnline() -> Bool { online }
}

final class FakeTransport: HttpTransport {
    struct Request { let url: URL; let headers: [String: String]; let body: [String: Any] }
    var requests: [Request] = []
    private var responses: [() throws -> HttpResponse] = []

    func respond(_ status: Int, body: String? = "{\"accepted\":0,\"rejected\":[]}", retryAfter: Int64? = nil) {
        responses.append { HttpResponse(status: status, body: body, retryAfterSeconds: retryAfter) }
    }

    func failWithNetworkError() {
        responses.append { throw TransportError(message: "offline") }
    }

    func post(url: URL, headers: [String: String], json: String) throws -> HttpResponse {
        requests.append(Request(url: url, headers: headers, body: Json.object(json) ?? [:]))
        guard !responses.isEmpty else { return HttpResponse(status: 200, body: "{\"accepted\":0,\"rejected\":[]}", retryAfterSeconds: nil) }
        return try responses.removeFirst()()
    }

    func events(_ request: Int) -> [[String: Any]] { requests[request].body["events"] as? [[String: Any]] ?? [] }
}
