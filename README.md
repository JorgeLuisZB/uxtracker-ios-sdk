# Cluphy iOS SDK

Native iOS SDK for Cluphy product analytics. Events are stored on disk, sent in order, retried with backoff, and never
block the main thread or crash your app.

- **iOS 13+** · **Dependencies:** none (Foundation, UIKit, Network, SQLite3, Compression) · Privacy manifest included

## Install

**Swift Package Manager** — File → Add Package Dependencies → `https://github.com/JorgeLuisZB/cluphy-ios-sdk.git`,
version `1.0.0-beta.3`, product `CluphySDK`.

**CocoaPods**

```ruby
pod 'CluphySDK', :git => 'https://github.com/JorgeLuisZB/cluphy-ios-sdk.git', :tag => '1.0.0-beta.3'
```

## Use

Initialize once, early (e.g. `application(_:didFinishLaunchingWithOptions:)`, on the main thread):

```swift
import CluphySDK

Cluphy.initialize(config: CluphyConfig(
    writeKey: "clu_pk_live_mx_…",                // project write key
    serverUrl: "https://cluphy.example.com/mx",  // your project's region
    debug: false
))
```

Then anywhere:

```swift
Cluphy.track("Order completed", properties: ["order_number": 1234, "total": 598.5])
Cluphy.screen("Cart")

Cluphy.identify("user_98231", traits: ["plan": "premium"])   // on login; never an email or phone
Cluphy.group("company", key: "company_417", traits: ["name": "Acme"])
Cluphy.unsetGroup("company")
Cluphy.register(["app_theme": "dark"])                       // added to every later event
Cluphy.unregister("app_theme")

Cluphy.reset()                                               // on logout
Cluphy.flush()                                               // send now (normally automatic)
Cluphy.distinctId                                            // user or anonymous id
```

## Consent

```swift
Cluphy.optOut()      // stops recording and deletes what wasn't sent
Cluphy.optIn()       // records again
Cluphy.isOptedOut
```

Both are remembered. If your app has to ask first, turn on `optOutByDefault`: nothing is stored or sent until `optIn()`,
and the installation counts from that moment. What was called before is lost, so call `identify`, `group` and `register`
after it.

## Configuration

| Parameter | Default | |
|---|---|---|
| `flushIntervalSeconds` | 30 | Automatic send interval (min 5) |
| `flushAt` | 20 | Send when this many events are queued (1–100) |
| `maxQueueSize` | 10,000 | Oldest events are dropped beyond it |
| `sessionTimeoutSeconds` | 1,800 | Time in background that starts a new session |
| `trackAppLifecycle` | true | `$app_installed`, `$app_updated`, `$app_opened`, `$app_backgrounded` |
| `optOutByDefault` | false | Store and send nothing until `optIn()`, for apps that ask first |
| `debug` | false | Verbose logs (subsystem `com.wzagroup.cluphy`); allows `http://` servers |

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
- Sending happens when the app opens, every `flushIntervalSeconds`, when `flushAt` events are queued, and when the
  app goes to the background (with a background task so the request can finish).
- Server errors and network failures retry with exponential backoff (up to 5 minutes); `429` waits for
  `Retry-After`; an invalid key stops sending until the next launch without deleting events.
- Events leave the queue only when Cluphy itself answers that it received or refused them. Any other answer, such
  as a wrong `serverUrl`, a proxy or a Wi-Fi sign-in page, keeps them, logs an error and is retried with the same backoff.
- Invalid properties (unsupported types, NaN, keys starting with `$`, nesting deeper than 3) are dropped with a
  warning; strings over 8,192 characters are truncated. `Date` values are sent as ISO 8601 text in UTC, and `URL` and
  `UUID` as text too.
- Names of events have up to 200 characters. Empty ones and those starting with `$` are ignored with a warning.

## For wrapper SDKs

An SDK that wraps this one, like the Flutter SDK, calls `Cluphy.setWrapper(name: "cluphy-flutter", version: …)` before
`initialize`, so events report the wrapper as `context.library` with this SDK as `library.core`.

## Development

```bash
xcodebuild test -scheme CluphySDK -destination 'platform=iOS Simulator,name=iPhone 16'

# Against a running backend:
TEST_RUNNER_CLUPHY_E2E_SERVER_URL=http://localhost:9001 TEST_RUNNER_CLUPHY_E2E_WRITE_KEY=clu_pk_test_mx_… \
  xcodebuild test -scheme CluphySDK -destination 'platform=iOS Simulator,name=iPhone 16' \
  -only-testing:CluphySDKTests/LiveBackendTests
```

Releases: write the changes in `CHANGELOG.md`, update `Cluphy.version` and the podspec version, then tag (e.g.
`1.0.0-beta.3`).
