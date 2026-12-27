# UxTracker iOS SDK

Native iOS SDK for UxTracker product analytics. It implements the UxTracker ingestion protocol v1
(`docs/spec/ingestion-protocol-v1.md` in the backend repository): events are stored on disk, sent in order,
retried with backoff, and never block the main thread or crash your app.

- **iOS 13+** · **Dependencies:** none (Foundation, UIKit, Network, SQLite3, Compression) · Privacy manifest included

## Install

**Swift Package Manager** — File → Add Package Dependencies → `https://github.com/JorgeLuisZB/uxtracker-ios-sdk.git`,
version `1.0.0-beta.2`, product `UxTrackerSDK`.

**CocoaPods**

```ruby
pod 'UxTrackerSDK', :git => 'https://github.com/JorgeLuisZB/uxtracker-ios-sdk.git', :tag => '1.0.0-beta.2'
```

## Use

Initialize once, early (e.g. `application(_:didFinishLaunchingWithOptions:)`, on the main thread):

```swift
import UxTrackerSDK

UxTracker.initialize(config: UxTrackerConfig(
    writeKey: "uxt_pk_live_mx_…",                // project write key
    serverUrl: "https://ingest.mx.example.com",   // your project's region
    debug: false
))
```

Then anywhere:

```swift
UxTracker.track("Menu day selected", properties: ["day": "monday", "menu_id": 1234])
UxTracker.screen("Dashboard")

UxTracker.identify("user_98231", traits: ["plan": "premium"])   // on login; never an email or phone
UxTracker.group("clinic", key: "clinic_417", traits: ["name": "Clínica Centro"])
UxTracker.register(["app_theme": "dark"])                      // added to every later event

UxTracker.reset()                                              // on logout
UxTracker.optOut() / UxTracker.optIn()                         // user consent
UxTracker.flush()                                              // send now (normally automatic)
```

## Configuration

| Parameter | Default | |
|---|---|---|
| `flushIntervalSeconds` | 30 | Automatic send interval (min 5) |
| `flushAt` | 20 | Send when this many events are queued (1–100) |
| `maxQueueSize` | 10,000 | Oldest events are dropped beyond it |
| `sessionTimeoutSeconds` | 1,800 | Time in background that starts a new session |
| `trackAppLifecycle` | true | `$app_installed`, `$app_updated`, `$app_opened`, `$app_backgrounded` |
| `optOutByDefault` | false | Send nothing until `optIn()` |
| `debug` | false | Verbose logs (subsystem `com.wzagroup.uxtracker`); allows `http://` servers |

## What it collects

`context.library`, `app` (name, version, build, bundle id), `device` (Apple, hardware model such as `iPhone15,2`,
type), `os` (`iOS`/`iPadOS` and version), `screen`, `locale`, `timezone` and `network` (Wi-Fi/cellular). It never
collects IDFA, IDFV, IP addresses, location or contacts, and never requests permissions. It isn't "tracking" in
App Tracking Transparency terms, so no ATT prompt is needed.

The bundled `PrivacyInfo.xcprivacy` declares product interaction and user id data for analytics, not linked to
tracking, and the UserDefaults API use (reason `CA92.1`). Include these in your app's privacy nutrition label.

## Behaviour

- Events are written to a SQLite queue in Application Support (excluded from backups) on a background queue and
  sent gzipped in batches of up to 100.
- Sending happens every `flushIntervalSeconds`, when `flushAt` events are queued, and when the app goes to the
  background (with a background task so the request can finish).
- Server errors and network failures retry with exponential backoff (up to 5 minutes); `429` waits for
  `Retry-After`; an invalid key stops sending until the next launch without deleting events.
- Events leave the queue only when UxTracker itself answers that it received or refused them. Any other answer, such
  as a wrong `serverUrl`, a proxy or a Wi-Fi sign-in page, keeps them, logs an error and is retried with the same backoff.
- Invalid properties (unsupported types, NaN, keys starting with `$`, nesting deeper than 3) are dropped with a
  warning; strings over 8,192 characters are truncated.

## For wrapper SDKs

Flutter and React Native wrappers call `UxTracker.setWrapper(name: "uxtracker-flutter", version: …)` before
`initialize`, so events report the wrapper as `context.library` with this SDK as `library.core`.

## Development

```bash
xcodebuild test -scheme UxTrackerSDK -destination 'platform=iOS Simulator,name=iPhone 16'

# Against a running backend:
TEST_RUNNER_UXTRACKER_E2E_SERVER_URL=http://localhost:7002 TEST_RUNNER_UXTRACKER_E2E_WRITE_KEY=uxt_pk_test_mx_… \
  xcodebuild test -scheme UxTrackerSDK -destination 'platform=iOS Simulator,name=iPhone 16' \
  -only-testing:UxTrackerSDKTests/LiveBackendTests
```

Releases: update `UxTracker.version` and the podspec version, then tag (e.g. `1.0.0-beta.2`).
