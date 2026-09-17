import Foundation

/// SDK configuration (ingestion protocol §10.1).
///
/// ```swift
/// let config = UxTrackerConfig(writeKey: "uxt_pk_live_mx_…", serverUrl: "https://ingest.mx.example.com")
/// ```
public struct UxTrackerConfig {
    /// Project write key (`uxt_pk_…`). Public by design: it can only send data.
    public let writeKey: String
    /// Ingestion host of the project's region. `https://` is required unless `debug` is on.
    public let serverUrl: String
    /// Seconds between automatic flushes. Minimum 5.
    public let flushIntervalSeconds: Int
    /// Flush as soon as this many events are queued. 1–100.
    public let flushAt: Int
    /// Queue capacity; the oldest events are dropped beyond it. Minimum 100.
    public let maxQueueSize: Int
    /// Seconds in background after which returning to the app starts a new session. Minimum 60.
    public let sessionTimeoutSeconds: Int
    /// Sends `$app_installed`, `$app_updated`, `$app_opened` and `$app_backgrounded` automatically.
    public let trackAppLifecycle: Bool
    /// Starts opted out until `UxTracker.optIn()` is called, for apps that ask for consent first.
    public let optOutByDefault: Bool
    /// Verbose logging (subsystem `com.wzagroup.uxtracker`), and allows `http://` servers for local development.
    public let debug: Bool

    public init(
        writeKey: String,
        serverUrl: String,
        flushIntervalSeconds: Int = 30,
        flushAt: Int = 20,
        maxQueueSize: Int = 10_000,
        sessionTimeoutSeconds: Int = 1_800,
        trackAppLifecycle: Bool = true,
        optOutByDefault: Bool = false,
        debug: Bool = false
    ) {
        self.writeKey = writeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var url = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        self.serverUrl = url
        self.flushIntervalSeconds = max(5, flushIntervalSeconds)
        self.flushAt = min(100, max(1, flushAt))
        self.maxQueueSize = max(100, maxQueueSize)
        self.sessionTimeoutSeconds = max(60, sessionTimeoutSeconds)
        self.trackAppLifecycle = trackAppLifecycle
        self.optOutByDefault = optOutByDefault
        self.debug = debug
    }

    /// Why the SDK can't run with this configuration, or nil when it can.
    var problem: String? {
        if !writeKey.hasPrefix("uxt_pk_") { return "writeKey must be a project write key (uxt_pk_…)" }
        if !serverUrl.hasPrefix("https://") && !(debug && serverUrl.hasPrefix("http://")) {
            return "serverUrl must start with https:// (http:// is only allowed with debug: true)"
        }
        if URL(string: serverUrl + "/v1/batch") == nil { return "serverUrl is not a valid URL" }
        return nil
    }
}
