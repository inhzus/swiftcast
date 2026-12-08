import Foundation
import SwiftCastPluginKit
import Testing
@testable import AppsPlugin

@MainActor
final class AppsPluginTests {
    /// A throwaway preferences domain, removed afterwards.
    private let suite = "SwiftCastTests-\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var preferences: PluginPreferences { PluginPreferences(pluginID: "apps", defaults: defaults) }

    deinit {
        // Removing the domain leaves its file behind.
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: URL.libraryDirectory.appending(path: "Preferences/\(suite).plist"))
    }

    private func makePlugin(_ apps: [AppEntry]) -> AppsPlugin {
        let plugin = AppsPlugin(database: .inMemory(schema: AppsPlugin.schema), preferences: preferences)
        plugin.engine.update(apps: apps)
        return plugin
    }

    @Test func mapsMatchesToRows() {
        let url = URL(filePath: "/Applications/Safari.app")
        let plugin = makePlugin([AppEntry(name: "Safari", bundleID: "com.apple.Safari", url: url)])
        #expect(plugin.results(for: "saf") == [ResultItem(
            id: "com.apple.Safari",
            title: "Safari",
            highlightedIndices: [0, 1, 2],
            icon: .file(url.path),
            actions: [ResultAction("Open", .openApplication(url)), ResultAction("Show in Finder", .revealInFinder(url))]
        )])
    }

    @Test func showsTheOriginalNameBelowATranslatedOne() {
        let url = URL(filePath: "/Applications/Calculator.app")
        let app = AppEntry(name: "计算器", bundleID: nil, url: url, alternateNames: ["Calculator"], originalName: "Calculator")
        let item = AppsPlugin.item(for: SearchResult(app: app), detail: "~/Apps")
        #expect(item.subtitle == "Calculator")
        #expect(item.detail == "~/Apps")
        let plain = AppEntry(name: "Safari", bundleID: nil, url: url)
        #expect(AppsPlugin.item(for: SearchResult(app: plain), detail: nil).subtitle == nil)
    }

    @Test func rowsUseTheAppsUsage() throws {
        let plugin = makePlugin(["Mail", "Maps"].map {
            AppEntry(name: $0, bundleID: nil, url: URL(filePath: "/Applications/\($0).app"))
        })
        let maps = try #require(plugin.engine.apps.first { $0.name == "Maps" })
        plugin.engine.usageBoost = { $0 == maps.id ? 30 : 0 }
        #expect(plugin.results(for: "ma").map(\.title) == ["Maps", "Mail"])
        #expect(plugin.results(for: "ma").map(\.match) == [.prefix, .prefix])
    }

    @Test func handsOverOldLaunchesOnce() {
        let database = Database.inMemory(schema: AppsPlugin.schema)
        let lastUsed = Date(timeIntervalSince1970: 1_000_000)
        database.execute("INSERT INTO launches (app_id, count, last_used) VALUES ('com.apple.Safari', 3, ?)",
                         [.double(lastUsed.timeIntervalSince1970)])
        let plugin = AppsPlugin(database: database, preferences: preferences)
        var imported: [[UsageRecord]] = []
        let context = PluginContext(importUsage: { imported.append($0) })
        plugin.handOverLaunches(to: context)
        plugin.handOverLaunches(to: context)
        #expect(imported == [[UsageRecord(id: "com.apple.Safari", count: 3, lastUsed: lastUsed)]])
    }

    @Test func settingsListDefaultAndAddedFolders() {
        let plugin = AppsPlugin(database: .inMemory(schema: AppsPlugin.schema), preferences: preferences)
        let extra = URL(filePath: "/tmp/MoreApps")
        // A default root and a repeat are dropped.
        plugin.setSetting("searchFolders", to: .folders([extra, AppIndexer.defaultRoots[0], extra]))
        #expect(plugin.settings.extraFolders == [extra])
        #expect(defaults.dictionary(forKey: "apps")?["searchFolders"] as? [String] == ["/tmp/MoreApps"])

        let reopened = AppsPlugin(database: .inMemory(schema: AppsPlugin.schema), preferences: preferences)
        #expect(reopened.settingsSections().first?.rows.first?.control == .folders(
            fixed: AppIndexer.defaultRoots, editable: [extra], addPrompt: "Choose folders to search for apps"))
    }

    @Test func followsSearchFoldersChangedOutsideTheApp() {
        let settings = AppsSettings(preferences: preferences)
        var changes = 0
        settings.onFoldersChange = { changes += 1 }
        defaults.set(["searchFolders": ["/tmp/A", "/tmp/B"]], forKey: "apps")
        #expect(settings.extraFolders.map(\.path) == ["/tmp/A", "/tmp/B"])
        // A folder from the open panel ends in a slash; it's the same folder.
        settings.extraFolders = [URL(filePath: "/tmp/A/"), URL(filePath: "/tmp/B/")]
        #expect(changes == 1)
        settings.extraFolders = []
        #expect(defaults.object(forKey: "apps") == nil)
        #expect(changes == 2)
    }
}
