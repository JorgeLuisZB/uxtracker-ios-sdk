import Foundation
import SQLite3

struct QueuedEvent {
    let id: Int64
    let json: String
}

/// Durable FIFO of serialized events (ingestion protocol §10.3).
protocol EventQueue: AnyObject {
    func add(_ json: String)
    func peek(limit: Int) -> [QueuedEvent]
    func remove(ids: [Int64])
    func count() -> Int
    /// Drops the oldest events beyond `max`. Returns how many were dropped.
    @discardableResult func trim(to max: Int) -> Int
    func clear()
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class SQLiteEventQueue: EventQueue {
    private var db: OpaquePointer?
    private let lock = NSLock()
    private let logger: Logger

    /// Opens (or creates) the queue in Application Support, excluded from iCloud backups.
    init?(directory: URL, logger: Logger) {
        self.logger = logger
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var mutableDirectory = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableDirectory.setResourceValues(values)
        } catch {
            logger.error("Could not create the event queue directory: \(error)")
            return nil
        }
        let path = directory.appendingPathComponent("events.sqlite").path
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            logger.error("Could not open the event queue")
            return nil
        }
        exec("PRAGMA journal_mode=WAL")
        exec("CREATE TABLE IF NOT EXISTS events (id INTEGER PRIMARY KEY AUTOINCREMENT, body TEXT NOT NULL)")
    }

    deinit {
        sqlite3_close(db)
    }

    static func defaultDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("uxtracker", isDirectory: true)
    }

    func add(_ json: String) {
        synchronized {
            withStatement("INSERT INTO events (body) VALUES (?)") { statement in
                sqlite3_bind_text(statement, 1, json, -1, SQLITE_TRANSIENT)
                if sqlite3_step(statement) != SQLITE_DONE { logger.error("Could not store an event") }
            }
        }
    }

    func peek(limit: Int) -> [QueuedEvent] {
        synchronized {
            var events: [QueuedEvent] = []
            withStatement("SELECT id, body FROM events ORDER BY id LIMIT ?") { statement in
                sqlite3_bind_int(statement, 1, Int32(limit))
                while sqlite3_step(statement) == SQLITE_ROW {
                    if let text = sqlite3_column_text(statement, 1) {
                        events.append(QueuedEvent(id: sqlite3_column_int64(statement, 0), json: String(cString: text)))
                    }
                }
            }
            return events
        }
    }

    func remove(ids: [Int64]) {
        guard !ids.isEmpty else { return }
        synchronized {
            exec("BEGIN")
            withStatement("DELETE FROM events WHERE id = ?") { statement in
                for id in ids {
                    sqlite3_bind_int64(statement, 1, id)
                    sqlite3_step(statement)
                    sqlite3_reset(statement)
                }
            }
            exec("COMMIT")
        }
    }

    func count() -> Int {
        synchronized { countUnlocked() }
    }

    @discardableResult
    func trim(to max: Int) -> Int {
        synchronized {
            let excess = countUnlocked() - max
            guard excess > 0 else { return 0 }
            withStatement("DELETE FROM events WHERE id IN (SELECT id FROM events ORDER BY id LIMIT ?)") { statement in
                sqlite3_bind_int(statement, 1, Int32(excess))
                sqlite3_step(statement)
            }
            return excess
        }
    }

    func clear() {
        synchronized { exec("DELETE FROM events") }
    }

    private func countUnlocked() -> Int {
        var result = 0
        withStatement("SELECT COUNT(*) FROM events") { statement in
            if sqlite3_step(statement) == SQLITE_ROW { result = Int(sqlite3_column_int(statement, 0)) }
        }
        return result
    }

    private func synchronized<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    private func exec(_ sql: String) {
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func withStatement(_ sql: String, _ body: (OpaquePointer?) -> Void) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            logger.error("Event queue query failed: \(String(cString: sqlite3_errmsg(db)))")
            return
        }
        defer { sqlite3_finalize(statement) }
        body(statement)
    }
}

final class InMemoryEventQueue: EventQueue {
    private var nextId: Int64 = 1
    private var events: [QueuedEvent] = []
    private let lock = NSLock()

    func add(_ json: String) { lock.lock(); defer { lock.unlock() }; events.append(QueuedEvent(id: nextId, json: json)); nextId += 1 }
    func peek(limit: Int) -> [QueuedEvent] { lock.lock(); defer { lock.unlock() }; return Array(events.prefix(limit)) }
    func remove(ids: [Int64]) { lock.lock(); defer { lock.unlock() }; let set = Set(ids); events.removeAll { set.contains($0.id) } }
    func count() -> Int { lock.lock(); defer { lock.unlock() }; return events.count }
    @discardableResult func trim(to max: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        let excess = events.count - max
        guard excess > 0 else { return 0 }
        events.removeFirst(excess)
        return excess
    }
    func clear() { lock.lock(); defer { lock.unlock() }; events.removeAll() }
}
