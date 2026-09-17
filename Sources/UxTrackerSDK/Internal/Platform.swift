import Foundation
import os.log

protocol Clock {
    func nowMillis() -> Int64
}

struct SystemClock: Clock {
    func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

protocol Logger: AnyObject {
    func debug(_ message: @autoclosure () -> String)
    func warn(_ message: String)
    func error(_ message: String)
}

final class OSLogger: Logger {
    private let log = OSLog(subsystem: "com.wzagroup.uxtracker", category: "UxTracker")
    private let debugEnabled: Bool

    init(debug: Bool) {
        debugEnabled = debug
    }

    func debug(_ message: @autoclosure () -> String) {
        guard debugEnabled else { return }
        os_log("%{public}@", log: log, type: .debug, message())
    }

    func warn(_ message: String) {
        os_log("%{public}@", log: log, type: .default, message)
    }

    func error(_ message: String) {
        os_log("%{public}@", log: log, type: .error, message)
    }
}

/// Serial background work (ingestion protocol §10.5): calls return at once and nothing runs on the main thread.
protocol TaskRunner {
    func execute(_ task: @escaping () -> Void)
    func schedule(afterMillis delay: Int64, _ task: @escaping () -> Void)
}

final class QueueTaskRunner: TaskRunner {
    private let queue: DispatchQueue

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .utility)
    }

    func execute(_ task: @escaping () -> Void) {
        queue.async(execute: task)
    }

    func schedule(afterMillis delay: Int64, _ task: @escaping () -> Void) {
        queue.asyncAfter(deadline: .now() + .milliseconds(Int(max(0, delay))), execute: task)
    }
}

enum Iso8601 {
    /// RFC 3339 in UTC with milliseconds.
    static func format(millis: Int64) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
    }
}

enum Json {
    static func string(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func object(_ string: String?) -> [String: Any]? {
        guard let data = string?.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
