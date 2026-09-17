import Foundation
import Network
#if canImport(UIKit)
import UIKit
#endif

struct LibraryInfo {
    let name: String
    let version: String
    let core: String?

    var header: String { "\(name)/\(version)" }
}

struct AppVersion: Equatable {
    let version: String?
    let build: String?
}

/// Automatically collected `context` (§4.4) and device state the SDK needs.
protocol ContextProvider: AnyObject {
    func context() -> [String: Any]
    func appVersion() -> AppVersion
    func isOnline() -> Bool
}

final class DeviceContextProvider: ContextProvider {
    private let staticContext: [String: Any]
    private let version: AppVersion
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var path: NWPath?

    /// Reads UIKit values, so it hops to the main thread when created elsewhere.
    init(library: LibraryInfo, bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]
        version = AppVersion(version: info["CFBundleShortVersionString"] as? String, build: info["CFBundleVersion"] as? String)

        var libraryInfo: [String: Any] = ["name": library.name, "version": library.version]
        if let core = library.core { libraryInfo["core"] = core }
        var app: [String: Any] = [:]
        if let name = (info["CFBundleDisplayName"] ?? info["CFBundleName"]) as? String { app["name"] = name }
        if let appVersion = version.version { app["version"] = appVersion }
        if let build = version.build { app["build"] = build }
        if let namespace = bundle.bundleIdentifier { app["namespace"] = namespace }
        var context: [String: Any] = ["library": libraryInfo, "app": app]
        let device = Self.onMain { Self.uiContext() }
        context.merge(device) { current, _ in current }
        staticContext = context

        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.lock.lock()
            self.path = path
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "com.wzagroup.uxtracker.network", qos: .utility))
    }

    deinit {
        monitor.cancel()
    }

    func context() -> [String: Any] {
        var context = staticContext
        context["locale"] = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        context["timezone"] = TimeZone.current.identifier
        lock.lock()
        let current = path
        lock.unlock()
        if let current = current, current.status == .satisfied {
            context["network"] = ["wifi": current.usesInterfaceType(.wifi), "cellular": current.usesInterfaceType(.cellular)]
        }
        return context
    }

    func appVersion() -> AppVersion { version }

    /// Until the monitor reports, assume online rather than holding events back.
    func isOnline() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return path.map { $0.status == .satisfied } ?? true
    }

    private static func uiContext() -> [String: Any] {
        var context: [String: Any] = [
            "device": ["manufacturer": "Apple", "model": hardwareModel(), "type": deviceType()],
        ]
        #if canImport(UIKit)
        let device = UIDevice.current
        let osName = device.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        context["os"] = ["name": osName, "version": device.systemVersion]
        let screen = UIScreen.main
        context["screen"] = ["width": Int(screen.nativeBounds.width), "height": Int(screen.nativeBounds.height), "density": Double(screen.nativeScale)]
        #endif
        return context
    }

    /// Raw identifier such as "iPhone15,2" (the server maps it to a marketing name). "arm64"/"x86_64" in the simulator.
    private static func hardwareModel() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    private static func deviceType() -> String {
        #if canImport(UIKit)
        switch UIDevice.current.userInterfaceIdiom {
        case .pad: return "tablet"
        case .tv: return "tv"
        case .phone: return "phone"
        default: return "other"
        }
        #else
        return "desktop"
        #endif
    }

    private static func onMain<T>(_ work: () -> T) -> T {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }
}
