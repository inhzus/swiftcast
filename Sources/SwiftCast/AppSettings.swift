import Foundation
import Observation
import SwiftCastPluginKit

/// App-wide preferences (plugins keep their own, see `PluginPreferences`), persisted in
/// `UserDefaults`. Edits made outside the app (`defaults write`, a sync tool) are picked up
/// while it runs. Launch at login isn't here: it lives in `SMAppService`, which is the source
/// of truth for it. State that belongs to this Mac, such as where the panel sits, is in
/// `LocalState`.
@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: DefaultsObserver?

    /// The global shortcut that toggles the launcher.
    var shortcut: Shortcut {
        didSet { save(shortcut, forKey: Key.hotKey) }
    }

    /// Global shortcuts that open plugins' views, by plugin ID, where the user changed them:
    /// a missing ID uses the plugin's `defaultViewShortcut`, `nil` means turned off.
    var viewShortcuts: [String: Shortcut?] {
        didSet { save(viewShortcuts, forKey: Key.viewShortcuts) }
    }

    /// How long after closing the panel a reopen brings back the last search; 0 never does.
    var restoreInterval: TimeInterval {
        didSet { defaults.set(restoreInterval, forKey: Key.restoreInterval) }
    }

    /// Which keyboard input source the launcher's search types in.
    var launcherInputSource: LauncherInputSource {
        didSet { save(launcherInputSource, forKey: Key.launcherInputSource) }
    }

    /// IDs of plugins the user turned off. Stored as the ones turned off so that a newly
    /// added plugin starts on.
    var disabledPlugins: Set<String> {
        didSet {
            defaults.set(disabledPlugins.sorted(), forKey: Key.disabledPlugins)
            onPluginsChange()
        }
    }

    @ObservationIgnored var onPluginsChange: () -> Void = {}
    /// The shortcuts changed outside the app, so the saved ones need registering again.
    @ObservationIgnored var onShortcutsChange: () -> Void = {}

    private enum Key {
        static let hotKey = "hotKey"
        static let viewShortcuts = "viewShortcuts"
        static let restoreInterval = "restoreInterval"
        static let launcherInputSource = "launcherInputSource"
        static let disabledPlugins = "disabledPlugins"
        static let all = [hotKey, viewShortcuts, restoreInterval, launcherInputSource, disabledPlugins]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        shortcut = Self.loadShortcut(defaults)
        viewShortcuts = Self.loadViewShortcuts(defaults)
        restoreInterval = Self.loadRestoreInterval(defaults)
        launcherInputSource = Self.loadLauncherInputSource(defaults)
        disabledPlugins = Self.loadDisabledPlugins(defaults)
        // Data that used to live here: plugin data, and state that moved to `LocalState`.
        // None of it is migrated.
        for key in ["searchFolders", "launchHistory", "queryHistory", "launcherPlacement", "lastLauncherInputSource"] {
            defaults.removeObject(forKey: key)
        }
        observer = DefaultsObserver(defaults, keys: Key.all) { [weak self] in self?.reload() }
    }

    /// The shortcut that opens `plugin`'s view, if it has a view and one is set.
    func viewShortcut(for plugin: any LauncherPlugin) -> Shortcut? {
        guard plugin.viewTitle != nil else { return nil }
        if let chosen = viewShortcuts[plugin.id] { return chosen }
        return plugin.defaultViewShortcut
    }

    /// Reads the saved values again, changing only those that differ, so the app's own
    /// writes (which also land here) change nothing.
    private func reload() {
        let shortcut = Self.loadShortcut(defaults)
        let viewShortcuts = Self.loadViewShortcuts(defaults)
        let shortcutsChanged = shortcut != self.shortcut || viewShortcuts != self.viewShortcuts
        if shortcut != self.shortcut { self.shortcut = shortcut }
        if viewShortcuts != self.viewShortcuts { self.viewShortcuts = viewShortcuts }
        let restoreInterval = Self.loadRestoreInterval(defaults)
        if restoreInterval != self.restoreInterval { self.restoreInterval = restoreInterval }
        let launcherInputSource = Self.loadLauncherInputSource(defaults)
        if launcherInputSource != self.launcherInputSource { self.launcherInputSource = launcherInputSource }
        let disabledPlugins = Self.loadDisabledPlugins(defaults)
        if disabledPlugins != self.disabledPlugins { self.disabledPlugins = disabledPlugins }
        if shortcutsChanged {
            Log.info("shortcuts changed outside the app", category: "settings")
            onShortcutsChange()
        }
    }

    private static func loadShortcut(_ defaults: UserDefaults) -> Shortcut {
        decode(Shortcut.self, defaults, Key.hotKey) ?? .default
    }

    private static func loadViewShortcuts(_ defaults: UserDefaults) -> [String: Shortcut?] {
        decode([String: Shortcut?].self, defaults, Key.viewShortcuts) ?? [:]
    }

    private static func loadRestoreInterval(_ defaults: UserDefaults) -> TimeInterval {
        defaults.object(forKey: Key.restoreInterval) as? TimeInterval ?? 60
    }

    private static func loadLauncherInputSource(_ defaults: UserDefaults) -> LauncherInputSource {
        decode(LauncherInputSource.self, defaults, Key.launcherInputSource) ?? .unchanged
    }

    private static func loadDisabledPlugins(_ defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: Key.disabledPlugins) ?? [])
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ defaults: UserDefaults, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func save(_ value: some Encodable, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }
}

/// Which keyboard input source the launcher's search types in.
enum LauncherInputSource: Codable, Hashable {
    /// Whatever the user's app is using.
    case unchanged
    /// The one the launcher was last closed with.
    case lastUsed
    /// Always this one (a TIS input source ID).
    case fixed(String)
}
