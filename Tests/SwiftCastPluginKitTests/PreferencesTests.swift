import Foundation
import Testing
import SwiftCastPluginKit

@MainActor
final class PreferencesTests {
    private let suite = "SwiftCastTests-\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    deinit {
        // Removing the domain leaves its file behind.
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: URL.libraryDirectory.appending(path: "Preferences/\(suite).plist"))
    }

    @Test func keepsAPluginsSettingsInOneDictionary() {
        let preferences = PluginPreferences(pluginID: "demo", defaults: defaults)
        #expect(preferences.int("count") == nil)
        preferences.set(3, forKey: "count")
        preferences.set(["/a"], forKey: "folders")
        #expect(preferences.int("count") == 3)
        #expect(preferences.stringArray("folders") == ["/a"])
        #expect(defaults.dictionary(forKey: "demo")?.count == 2)
        preferences.set(nil, forKey: "count")
        preferences.set(nil, forKey: "folders")
        #expect(defaults.object(forKey: "demo") == nil)
    }

    @Test func observesChangesUntilReleased() {
        let preferences = PluginPreferences(pluginID: "demo", defaults: defaults)
        var calls = 0
        var observer: DefaultsObserver? = preferences.observe { calls += 1 }
        defaults.set(["count": 1], forKey: "demo")
        #expect(calls == 1)
        defaults.set(1, forKey: "other")
        #expect(calls == 1)
        _ = observer
        observer = nil
        defaults.set(["count": 2], forKey: "demo")
        #expect(calls == 1)
    }
}
