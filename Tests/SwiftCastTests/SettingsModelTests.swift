import Foundation
import SwiftCastCore
import SwiftCastPluginKit
import Testing
@testable import SwiftCast

@MainActor
@Suite("Settings model", .serialized)
struct SettingsModelTests {
    // MARK: Sidebar and navigation

    @Test("General's badge counts permissions enabled plugins need but don't have")
    func generalBadge() {
        let fixture = SettingsFixture()
        let model = fixture.model
        #expect(model.permissionNeeds.map(\.permission) == [.accessibility, .fullDiskAccess])
        #expect(model.missingPermissions == [.accessibility, .fullDiskAccess])
        #expect(model.generalBadge == 2)

        fixture.grant([.accessibility])
        #expect(model.missingPermissions == [.fullDiskAccess])
        #expect(model.generalBadge == 1)
        #expect(model.isGranted(.accessibility))

        model.setEnabled(false, "apps")
        #expect(model.permissionNeeds.map(\.permission) == [.accessibility])
        #expect(model.generalBadge == 0)
    }

    @Test("Permission needs name each plugin and reason, in a stable order")
    func permissionNeeds() throws {
        let fixture = SettingsFixture()
        fixture.apps.permissions.append(PermissionNeed(.accessibility, reason: "To open apps"))
        let accessibility = try #require(fixture.model.permissionNeeds.first)
        #expect(accessibility.permission == .accessibility)
        #expect(accessibility.uses.map(\.plugin) == ["Clipboard", "Applications"])
        #expect(accessibility.uses.map(\.reason) == ["To paste entries into the app you're in", "To open apps"])
    }

    @Test("The title follows the page, falling back for an unknown plugin")
    func title() {
        let fixture = SettingsFixture()
        let model = fixture.model
        #expect(model.title == "General")
        fixture.navigation.page = .statistics
        #expect(model.title == "Statistics")
        fixture.navigation.page = .plugin("apps")
        #expect(model.title == "Applications")
        #expect(fixture.view.title == "Applications")
        fixture.navigation.page = .plugin("gone")
        #expect(model.title == "Settings")
        fixture.navigation.page = nil
        #expect(model.page == .general)
        #expect(model.title == "General")
    }

    @Test("Turning a plugin off and on saves the disabled set")
    func disabling() {
        let fixture = SettingsFixture()
        let model = fixture.model
        #expect(model.enabledPlugins.map(\.id) == ["clipboard", "apps", "calculator"])

        model.setEnabled(false, "clipboard")
        #expect(fixture.settings.disabledPlugins == ["clipboard"])
        #expect(!model.isEnabled(fixture.clipboard))
        #expect(model.enabledPlugins.map(\.id) == ["apps", "calculator"])
        #expect(fixture.defaults.stringArray(forKey: "disabledPlugins") == ["clipboard"])

        model.setEnabled(true, "clipboard")
        #expect(fixture.settings.disabledPlugins.isEmpty)
        #expect(model.isEnabled(fixture.clipboard))
    }

    // MARK: Shortcuts

    @Test("A rejected shortcut shows why and keeps the old one; an accepted one clears it")
    func shortcutErrors() {
        let fixture = SettingsFixture()
        let model = fixture.model
        #expect(!model.canResetShortcut)

        fixture.fakes.shortcutError = "In use"
        model.setShortcut(SettingsFixture.otherShortcut)
        #expect(model.shortcutError == "In use")
        #expect(fixture.settings.shortcut == .default)

        fixture.fakes.shortcutError = nil
        model.setShortcut(SettingsFixture.otherShortcut)
        #expect(model.shortcutError == nil)
        #expect(fixture.settings.shortcut == SettingsFixture.otherShortcut)
        #expect(model.canResetShortcut)

        model.resetShortcut()
        #expect(fixture.settings.shortcut == .default)
        #expect(fixture.fakes.calls == [
            .setShortcut(SettingsFixture.otherShortcut),
            .setShortcut(SettingsFixture.otherShortcut),
            .setShortcut(.default),
        ])
    }

    @Test("View shortcuts clear, reset and keep errors per plugin")
    func viewShortcuts() {
        let fixture = SettingsFixture()
        let model = fixture.model
        let clipboard = fixture.clipboard
        #expect(model.viewShortcut(for: clipboard) == SettingsFixture.clipboardShortcut)
        #expect(model.canClearViewShortcut(clipboard))
        #expect(!model.canResetViewShortcut(clipboard))
        #expect(model.viewShortcut(for: fixture.apps) == nil)

        model.clearViewShortcut(clipboard)
        #expect(model.viewShortcut(for: clipboard) == nil)
        #expect(!model.canClearViewShortcut(clipboard))
        #expect(model.canResetViewShortcut(clipboard))

        fixture.fakes.viewShortcutErrors["clipboard"] = "Taken"
        model.setViewShortcut(SettingsFixture.otherShortcut, "clipboard")
        #expect(model.viewShortcutErrors == ["clipboard": "Taken"])
        #expect(model.viewShortcut(for: clipboard) == nil)

        fixture.fakes.viewShortcutErrors = [:]
        model.resetViewShortcut(clipboard)
        #expect(model.viewShortcutErrors.isEmpty)
        #expect(model.viewShortcut(for: clipboard) == SettingsFixture.clipboardShortcut)
        #expect(fixture.fakes.calls == [
            .setViewShortcut(nil, "clipboard"),
            .setViewShortcut(SettingsFixture.otherShortcut, "clipboard"),
            .setViewShortcut(SettingsFixture.clipboardShortcut, "clipboard"),
        ])
    }

    @Test("Recording suspends the app's hotkeys through the actions")
    func recording() {
        let fixture = SettingsFixture()
        fixture.model.setRecording(true)
        fixture.model.setRecording(false)
        #expect(fixture.fakes.calls == [.setRecording(true), .setRecording(false)])
    }

    // MARK: General

    @Test("Launch at login reflects the login item and shows a failure")
    func launchAtLogin() {
        let fixture = SettingsFixture()
        let model = fixture.model
        #expect(!model.launchAtLogin)

        model.setLaunchAtLogin(true)
        #expect(model.launchAtLogin)
        #expect(model.loginError == nil)

        fixture.fakes.loginFailure = .init(errorDescription: "Not permitted")
        model.setLaunchAtLogin(false)
        #expect(model.loginError == "Not permitted")
        #expect(model.launchAtLogin, "stays what the system says")

        fixture.fakes.loginFailure = nil
        model.setLaunchAtLogin(false)
        #expect(model.loginError == nil)
        #expect(!model.launchAtLogin)
        #expect(fixture.fakes.calls == [.setLaunchAtLogin(true), .setLaunchAtLogin(false), .setLaunchAtLogin(false)])
    }

    @Test("Input source choices keep a chosen source that's no longer enabled")
    func inputSources() {
        let fixture = SettingsFixture()
        let model = fixture.model
        #expect(model.inputSourceOptions.map(\.id) == ["com.apple.keylayout.ABC", "com.apple.keylayout.German"])

        fixture.settings.launcherInputSource = .fixed("com.apple.keylayout.German")
        #expect(model.inputSourceOptions.count == 2)

        fixture.settings.launcherInputSource = .fixed("com.example.Gone")
        #expect(model.inputSourceOptions.last == .init(id: "com.example.Gone", title: "com.example.Gone"))
        #expect(model.inputSourceOptions.count == 3)
    }

    @Test("Restore choices cover never through ten minutes, including the default")
    func restoreChoices() {
        let seconds = SettingsModel.restoreChoices.map(\.seconds)
        #expect(seconds == [0, 15, 30, 60, 120, 300, 600])
        #expect(seconds.contains(SettingsFixture().settings.restoreInterval))
    }

    @Test("Permission and log buttons go through the environment")
    func environmentActions() {
        let fixture = SettingsFixture()
        fixture.model.openSettings(for: .fullDiskAccess)
        fixture.model.showLogs()
        #expect(fixture.fakes.calls == [.openPermissionSettings(.fullDiskAccess), .showLogs])
    }

    // MARK: Clearing

    @Test("Clearing history and usage asks first, then shows Cleared until the next visit")
    func clearing() {
        let fixture = SettingsFixture()
        let model = fixture.model

        model.requestClearHistory()
        #expect(model.confirmingClearHistory)
        #expect(fixture.fakes.calls.isEmpty)
        model.confirmClearHistory()
        #expect(!model.confirmingClearHistory)
        #expect(model.historyCleared)

        model.requestClearUsage()
        #expect(model.confirmingClearUsage)
        model.confirmClearUsage()
        #expect(model.usageCleared)
        #expect(fixture.fakes.calls == [.clearSearchHistory, .clearUsage])

        fixture.view.resetTransientState()
        #expect(!model.historyCleared)
        #expect(!model.usageCleared)
    }

    @Test("Clearing statistics empties every range")
    func clearStatistics() {
        let fixture = SettingsFixture()
        fixture.fillStatistics()
        fixture.statisticsState.confirmingClear = true
        fixture.model.confirmClearStatistics()
        #expect(!fixture.statisticsState.confirmingClear)
        #expect(fixture.fakes.calls == [.clearStatistics])
        fixture.statisticsState.range = .all
        #expect(fixture.statisticsState.content(plugins: fixture.plugins, stats: fixture.stats).topPlugins.isEmpty)
    }
}

@MainActor
@Suite("Plugin settings state", .serialized)
struct PluginSettingsStateTests {
    @Test("Toggle and choice rows pass their value to the plugin and redraw")
    func toggleAndChoice() {
        let fixture = SettingsFixture()
        let state = fixture.pluginState
        let plugin = fixture.clipboard
        let revision = state.revision

        state.set(plugin, "images", .bool(false))
        state.set(plugin, "retention", .choice("month"))
        #expect(plugin.setCalls == [.init(id: "images", value: .bool(false)), .init(id: "retention", value: .choice("month"))])
        #expect(state.revision == revision + 2)
        let rows = state.sections(of: plugin).flatMap(\.rows)
        #expect(rows.first { $0.id == "images" }?.control == .toggle(false))
        #expect(plugin.control("retention") == .choice(selected: "month", options: [
            .init(id: "day", label: "A Day"), .init(id: "week", label: "A Week"), .init(id: "month", label: "A Month"),
        ]))
    }

    @Test("Number rows are kept within their range")
    func numberValidation() {
        let fixture = SettingsFixture()
        let state = fixture.pluginState
        let plugin = fixture.clipboard

        state.setNumber(plugin, "limit", 5, in: 10...500)
        state.setNumber(plugin, "limit", 9_000, in: 10...500)
        state.setNumber(plugin, "limit", 42, in: 10...500)
        #expect(plugin.setCalls.map(\.value) == [.int(10), .int(500), .int(42)])
        #expect(plugin.control("limit") == .number(42, range: 10...500))
    }

    @Test("Buttons run at once, after confirming, or not at all when disabled")
    func buttons() throws {
        let fixture = SettingsFixture()
        let state = fixture.pluginState
        let plugin = fixture.clipboard
        let rows = plugin.sections.flatMap(\.rows)
        let reindex = try #require(rows.first { $0.id == "reindex" })
        let clear = try #require(rows.first { $0.id == "clear" })
        let export = try #require(rows.first { $0.id == "export" })

        state.press(plugin, reindex)
        #expect(plugin.performed == ["reindex"])
        #expect(state.confirming == nil)

        state.press(plugin, clear)
        #expect(state.confirming == "clear")
        #expect(plugin.performed == ["reindex"])
        state.confirm(plugin, "clear")
        #expect(state.confirming == nil)
        #expect(plugin.performed == ["reindex", "clear"])

        state.press(plugin, export)
        #expect(plugin.performed == ["reindex", "clear"])
        // A row that isn't a button does nothing either.
        let images = try #require(rows.first { $0.id == "images" })
        state.press(plugin, images)
        #expect(plugin.performed == ["reindex", "clear"])
    }

    @Test("Folder rows add what the picker chose and remove one folder")
    func folders() {
        let fixture = SettingsFixture()
        let state = fixture.pluginState
        let plugin = fixture.clipboard
        let library = URL(fileURLWithPath: "/Library")
        let users = URL(fileURLWithPath: "/Users")

        fixture.fakes.pickedFolders = []
        state.addFolders(plugin, "folders", to: [library], prompt: "Choose folders to watch")
        #expect(plugin.setCalls.isEmpty, "cancelling the picker changes nothing")

        fixture.fakes.pickedFolders = [users]
        state.addFolders(plugin, "folders", to: [library], prompt: "Choose folders to watch")
        #expect(plugin.setCalls.last?.value == .folders([library, users]))

        state.removeFolder(plugin, "folders", library, from: [library, users])
        #expect(plugin.setCalls.last?.value == .folders([users]))
        #expect(fixture.fakes.calls == [
            .pickFolders(prompt: "Choose folders to watch"), .pickFolders(prompt: "Choose folders to watch"),
        ])
        #expect(plugin.control("folders") == .folders(
            fixed: [URL(fileURLWithPath: "/Applications")], editable: [users], addPrompt: "Choose folders to watch"))
    }
}

/// What `SettingsFixture.fillStatistics()` shows for a range.
struct RangeCase: Sendable, CustomTestStringConvertible {
    var range: UsageStats.Range
    var pluginIDs: [String]
    var pluginCounts: [Int]
    var itemTitles: [String]
    var itemCounts: [Int]
    var testDescription: String { "\(range)" }
}

@MainActor
@Suite("Statistics settings", .serialized)
struct StatisticsSettingsTests {
    @Test("With no usage every list is empty, and tracked plugins still get a section")
    func empty() {
        let fixture = SettingsFixture()
        for range in UsageStats.Range.allCases {
            fixture.statisticsState.range = range
            let content = fixture.statisticsState.content(plugins: fixture.plugins, stats: fixture.stats)
            #expect(content.topPlugins.isEmpty, "\(range)")
            #expect(content.itemSections == [.init(id: "apps", title: "Applications", rows: [])], "\(range)")
        }
    }

    nonisolated static let rangeCases = [
        RangeCase(range: .today, pluginIDs: ["apps", "clipboard"], pluginCounts: [3, 2],
                  itemTitles: ["Safari"], itemCounts: [3]),
        RangeCase(range: .week, pluginIDs: ["apps", "clipboard", "calculator"], pluginCounts: [4, 2, 1],
                  itemTitles: ["Safari"], itemCounts: [4]),
        // A tie sorts by title.
        RangeCase(range: .month, pluginIDs: ["apps", "clipboard", "calculator"], pluginCounts: [8, 2, 1],
                  itemTitles: ["Notes", "Safari"], itemCounts: [4, 4]),
        RangeCase(range: .quarter, pluginIDs: ["apps", "clipboard", "calculator"], pluginCounts: [10, 2, 1],
                  itemTitles: ["Safari", "Notes"], itemCounts: [6, 4]),
        RangeCase(range: .all, pluginIDs: ["apps", "clipboard", "calculator"], pluginCounts: [10, 7, 1],
                  itemTitles: ["Safari", "Notes"], itemCounts: [6, 4]),
    ]

    @Test("Each range counts only the days it covers", arguments: rangeCases)
    func ranges(_ expected: RangeCase) {
        let fixture = SettingsFixture()
        fixture.fillStatistics()
        fixture.statisticsState.range = expected.range
        let content = fixture.statisticsState.content(plugins: fixture.plugins, stats: fixture.stats)
        #expect(content.topPlugins.map(\.id) == expected.pluginIDs)
        #expect(content.topPlugins.map(\.count) == expected.pluginCounts)
        #expect(content.itemSections.map(\.id) == ["apps"])
        #expect(content.itemSections.first?.rows.map(\.title) == expected.itemTitles)
        #expect(content.itemSections.first?.rows.map(\.count) == expected.itemCounts)
    }

    @Test("Rows take the plugin's name and icon, or the ID for a plugin that's gone")
    func rowLabels() throws {
        let fixture = SettingsFixture()
        fixture.fillStatistics()
        fixture.statisticsState.range = .all
        let content = fixture.statisticsState.content(plugins: [fixture.apps], stats: fixture.stats)
        let apps = try #require(content.topPlugins.first { $0.id == "apps" })
        #expect(apps.title == "Applications")
        #expect(apps.icon == fixture.apps.icon)
        let gone = try #require(content.topPlugins.first { $0.id == "clipboard" })
        #expect(gone.title == "clipboard")
        #expect(gone.icon == .symbol("puzzlepiece.fill"))
        #expect(content.itemSections.first?.rows.first?.tintID == "apps")
    }

    @Test("The range defaults to a week and survives leaving the page")
    func rangePersists() {
        let fixture = SettingsFixture(page: .statistics)
        #expect(fixture.statisticsState.range == .week)
        fixture.statisticsState.range = .quarter
        fixture.navigation.page = .general
        fixture.navigation.page = .statistics
        #expect(fixture.model.statisticsState.range == .quarter)
    }
}
