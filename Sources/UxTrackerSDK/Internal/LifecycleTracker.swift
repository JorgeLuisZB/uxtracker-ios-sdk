#if canImport(UIKit)
import UIKit

/// Foreground/background from UIApplication notifications. Works when the SDK starts late (Flutter, React Native):
/// the current application state is read at registration.
final class LifecycleTracker {
    private let core: TrackerCore
    private let clock: Clock
    private var observers: [NSObjectProtocol] = []
    /// Whether the app has been visible in this process: a process launched in the background isn't "back".
    private var hasBeenForeground = false
    private var inForeground = false

    init(core: TrackerCore, clock: Clock) {
        self.core = core
        self.clock = clock
    }

    /// Must run on the main thread. Returns whether the app is in the foreground now.
    func register() -> Bool {
        inForeground = UIApplication.shared.applicationState != .background
        hasBeenForeground = inForeground
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.enteredForeground()
        })
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            self?.enteredBackground()
        })
        return inForeground
    }

    func enteredForeground() {
        guard !inForeground else { return }
        inForeground = true
        core.onForeground(at: clock.nowMillis(), fromBackground: hasBeenForeground)
        hasBeenForeground = true
    }

    func enteredBackground() {
        guard inForeground else { return }
        inForeground = false
        // Ask for time to finish sending before the app is suspended.
        var task = UIBackgroundTaskIdentifier.invalid
        task = UIApplication.shared.beginBackgroundTask(withName: "UxTracker flush") {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        core.onBackground(at: clock.nowMillis())
        core.flush {
            DispatchQueue.main.async {
                if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
            }
        }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }
}
#endif
