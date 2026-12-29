# Changelog

## 1.0.0-beta.3

- Breaking: UxTracker is now called Cluphy. The pod and the module are `CluphySDK`, and the types `Cluphy` and
  `CluphyConfig`.
- Create a new write key in the console: keys now start with `clu_pk_`.
- What an earlier version left on the phone is not read, so each installation counts as new once.
- Events are sent as soon as the app opens. Before, they could wait up to `flushIntervalSeconds`.

## 1.0.0-beta.2

- Events stay on the phone until UxTracker confirms them. Before, they were deleted when something else answered, like a
  proxy or a wrong `serverUrl`.
- Calling `initialize` outside the main thread can no longer freeze the app.
- A very long `Retry-After` from the server no longer closes the app.
- `optOutByDefault` stores nothing until `optIn()`: `distinctId` is nil, and the installation and the open app are
  recorded when the person accepts. Before, that installation was never counted.
- `optOut()` and `optIn()` take effect at once, also for `isOptedOut`, `identify` and `register`.
- A clock that goes back starts another session, instead of keeping the same one until it catches up.
- Names, ids and texts with emojis are measured as the server does, so it no longer refuses the longest ones.
- Properties can be `UUID`.
- Events and screens with a blank name are ignored, and so are the SDK's own names, like `$screen`, in `track`.
- `locale` no longer includes the preferences of the phone, such as the calendar.

## 1.0.0-beta.1

- New SDK: events on disk, batches, retries, sessions, users, groups and consent.
- Breaking: replaces the API of 0.0.x.
