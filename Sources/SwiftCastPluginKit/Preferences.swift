import Foundation

/// A plugin's settings, kept in `UserDefaults` (the app's preferences plist) as one dictionary
/// under the plugin's `id`, e.g. `clipboard = { maxItems = 1000; }`. Settings are what the user
/// chose; data that only makes sense on this Mac (history, usage, caches) goes in the plugin's
/// `Database` instead.
///
/// The plist can change under the app (`defaults write`, a sync tool), so a plugin observes its
/// settings and re-reads them.
@MainActor
public struct PluginPreferences {
    public let pluginID: String
    public let defaults: UserDefaults

    public init(pluginID: String, defaults: UserDefaults = .standard) {
        self.pluginID = pluginID
        self.defaults = defaults
    }

    private var values: [String: Any] { defaults.dictionary(forKey: pluginID) ?? [:] }

    public func int(_ key: String) -> Int? { values[key] as? Int }
    public func string(_ key: String) -> String? { values[key] as? String }
    public func stringArray(_ key: String) -> [String]? { values[key] as? [String] }
    public func bool(_ key: String) -> Bool? { values[key] as? Bool }

    /// Saves a plist value (number, string, array, dictionary…); `nil` removes the key.
    public func set(_ value: Any?, forKey key: String) {
        var values = values
        values[key] = value
        if values.isEmpty {
            defaults.removeObject(forKey: pluginID)
        } else {
            defaults.set(values, forKey: pluginID)
        }
    }

    /// Calls `onChange` whenever the plugin's settings change, from this app or another
    /// process, until the returned token is released. It also fires for the plugin's own
    /// writes, so compare with what's in memory before acting.
    public func observe(_ onChange: @escaping @MainActor () -> Void) -> DefaultsObserver {
        DefaultsObserver(defaults, keys: [pluginID], onChange: onChange)
    }
}

/// Watches `UserDefaults` keys with KVO, which, unlike `UserDefaults.didChangeNotification`,
/// also reports changes other processes make to the domain. Keys can't contain dots (KVO
/// reads them as key paths). Stops when released.
public final class DefaultsObserver: NSObject {
    private let defaults: UserDefaults
    private let keys: [String]
    private let onChange: @MainActor () -> Void

    public init(_ defaults: UserDefaults, keys: [String], onChange: @escaping @MainActor () -> Void) {
        precondition(keys.allSatisfy { !$0.contains(".") }, "KVO reads dotted keys as key paths")
        self.defaults = defaults
        self.keys = keys
        self.onChange = onChange
        super.init()
        for key in keys { defaults.addObserver(self, forKeyPath: key, options: [], context: nil) }
    }

    deinit {
        for key in keys { defaults.removeObserver(self, forKeyPath: key) }
    }

    override public func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                      change: [NSKeyValueChangeKey: Any]?,
                                      context: UnsafeMutableRawPointer?) {
        // The app's own writes arrive on the main thread, at once; others' on a background one.
        let onChange = onChange
        if Thread.isMainThread {
            MainActor.assumeIsolated { onChange() }
        } else {
            DispatchQueue.main.async { onChange() }
        }
    }
}
