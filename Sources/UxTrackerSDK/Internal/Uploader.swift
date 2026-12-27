import Foundation

/// Sends the queue in FIFO batches and applies the protocol's response rules (§5.1) and retry policy (§10.4).
/// Events leave the queue only when UxTracker itself says so: any other answer keeps them for a later try.
/// Runs only on the upload runner, one request at a time.
final class Uploader {
    static let maxBatchEvents = 100
    static let maxBodyBytes = 900_000
    static let envelopeOverheadBytes = 64
    static let maxBackoffSeconds: Int64 = 300
    static let defaultRetryAfterSeconds: Int64 = 60
    static let maxRetryAfterSeconds: Int64 = 3_600

    private let batchURL: URL
    private let writeKey: String
    private let library: LibraryInfo
    private let queue: EventQueue
    private let transport: HttpTransport
    private let contextProvider: ContextProvider
    private let clock: Clock
    private let runner: TaskRunner
    private let logger: Logger
    private let random: () -> Double

    private var attempt = 0
    private var notBeforeMillis: Int64 = 0
    private var retryScheduled = false
    private var batchLimit = Uploader.maxBatchEvents
    private let disabledLock = NSLock()
    private var disabled = false

    var isDisabled: Bool {
        disabledLock.lock()
        defer { disabledLock.unlock() }
        return disabled
    }

    init(batchURL: URL, writeKey: String, library: LibraryInfo, queue: EventQueue, transport: HttpTransport,
         contextProvider: ContextProvider, clock: Clock, runner: TaskRunner, logger: Logger,
         random: @escaping () -> Double = { Double.random(in: 0..<1) }) {
        self.batchURL = batchURL
        self.writeKey = writeKey
        self.library = library
        self.queue = queue
        self.transport = transport
        self.contextProvider = contextProvider
        self.clock = clock
        self.runner = runner
        self.logger = logger
        self.random = random
    }

    /// Sends batches until the queue is empty or a request can't succeed now.
    func flush() {
        while true {
            if isDisabled { return }
            let now = clock.nowMillis()
            if now < notBeforeMillis {
                scheduleRetry(afterMillis: notBeforeMillis - now)
                return
            }
            if !contextProvider.isOnline() {
                logger.debug("Offline; keeping \(self.queue.count()) events for later")
                return
            }

            let batch = nextBatch()
            if batch.isEmpty {
                batchLimit = Uploader.maxBatchEvents
                return
            }

            let response: HttpResponse
            do {
                response = try transport.post(url: batchURL, headers: headers(), json: envelope(batch, now: now))
            } catch {
                logger.debug("Network error sending \(batch.count) events: \(error)")
                backOff(now: now)
                return
            }
            if !handle(response, batch: batch, now: now) { return }
        }
    }

    /// Returns true to keep sending.
    private func handle(_ response: HttpResponse, batch: [QueuedEvent], now: Int64) -> Bool {
        let body = Json.object(response.body)
        let refused = (body?["error"] as? [String: Any])?["code"] != nil
        switch response.status {
        case 200 where body?["accepted"] is Int:
            queue.remove(ids: batch.map(\.id))
            attempt = 0
            // After a 413 split, grow back so a large backlog isn't sent one event at a time.
            batchLimit = min(Uploader.maxBatchEvents, batchLimit * 2)
            logRejections(body)
            return true
        case 413 where batch.count > 1:
            // Smaller batches lose nothing, whoever refused this one.
            batchLimit = batch.count / 2
            return true
        case 413 where refused:
            logger.warn("Dropping an event the server refuses as too large")
            queue.remove(ids: batch.map(\.id))
            return true
        case 401 where refused, 403 where refused:
            disabledLock.lock()
            disabled = true
            disabledLock.unlock()
            logger.error("Server refused the write key (\(response.status)): \(response.body ?? ""). Sending stops until the app restarts; events are kept.")
            return false
        case 400 where refused, 415 where refused:
            // Malformed batch: retrying can't fix it (§5.1).
            logger.error("Server rejected a batch of \(batch.count) events (\(response.status)): \(response.body ?? "")")
            queue.remove(ids: batch.map(\.id))
            return true
        case 429:
            let wait = min(max(1, response.retryAfterSeconds ?? Uploader.defaultRetryAfterSeconds), Uploader.maxRetryAfterSeconds)
            notBeforeMillis = now + wait * 1000
            logger.debug("Rate limited; retrying in \(wait)s")
            scheduleRetry(afterMillis: wait * 1000)
            return false
        case 500...599:
            backOff(now: now)
            return false
        default:
            // A wrong serverUrl, or a proxy or a Wi-Fi sign-in page that answered instead of UxTracker.
            // Only the first one is logged as an error, not every retry.
            if attempt == 0 {
                logger.error("The answer (\(response.status)) isn't from UxTracker's ingestion endpoint. Check serverUrl: \(batchURL). Events are kept.")
            }
            backOff(now: now)
            return false
        }
    }

    /// Up to `batchLimit` events and well under the 1 MB body limit (§3.2).
    private func nextBatch() -> [QueuedEvent] {
        var bytes = Uploader.envelopeOverheadBytes
        var batch: [QueuedEvent] = []
        for event in queue.peek(limit: batchLimit) {
            let size = event.json.utf8.count + 1
            if !batch.isEmpty && bytes + size > Uploader.maxBodyBytes { break }
            bytes += size
            batch.append(event)
        }
        return batch
    }

    /// `sent_at` is fresh on every attempt, retries included (§3.1).
    private func envelope(_ batch: [QueuedEvent], now: Int64) -> String {
        "{\"sent_at\":\"\(Iso8601.format(millis: now))\",\"events\":[" + batch.map(\.json).joined(separator: ",") + "]}"
    }

    private func headers() -> [String: String] {
        ["X-UxTracker-Key": writeKey, "X-UxTracker-Library": library.header]
    }

    /// Exponential backoff with full jitter: random(0, min(300, 2^attempt)) seconds (§10.4).
    private func backOff(now: Int64) {
        attempt += 1
        let cap = min(Uploader.maxBackoffSeconds, Int64(1) << Int64(min(attempt, 30)))
        let delay = Int64(random() * Double(cap) * 1000)
        notBeforeMillis = now + delay
        logger.debug("Send failed (attempt \(self.attempt)); retrying in \(delay)ms")
        scheduleRetry(afterMillis: delay)
    }

    private func scheduleRetry(afterMillis delay: Int64) {
        guard !retryScheduled else { return }
        retryScheduled = true
        runner.schedule(afterMillis: max(0, delay)) { [weak self] in
            self?.retryScheduled = false
            self?.flush()
        }
    }

    private func logRejections(_ body: [String: Any]?) {
        guard let rejected = body?["rejected"] as? [[String: Any]] else { return }
        for item in rejected {
            logger.warn("Server rejected event \(item["event_id"] ?? ""): \(item["code"] ?? "") (\(item["message"] ?? ""))")
        }
    }
}
