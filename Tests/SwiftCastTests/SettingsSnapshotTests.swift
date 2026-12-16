import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import SwiftUI
import Testing
@testable import CalculatorPlugin
@testable import EmojiPlugin
@testable import SnippetPlugin
@testable import SwiftCast

/// Offscreen image snapshots for Settings across light (`.aqua`) and dark (`.darkAqua`)
/// appearances at fixed 2x scale, with deterministic `en_US` locale, UTC calendar, animations
/// disabled, isolated preferences, in-memory databases, and isolated system services. Never
/// shows a window or activates the app.
@MainActor
@Suite("Settings snapshots", .serialized)
struct SettingsSnapshotTests {
    private static let enUSLocale = Locale(identifier: "en_US")
    private static let utcTimeZone = TimeZone(identifier: "UTC")!

    private static let detailWidth = SettingsFixture.detailSize.width
    private static let sidebarSize = NSSize(width: SettingsFixture.sidebarSize.width, height: 340)
    private static let generalSize = NSSize(width: detailWidth, height: 1050)
    private static let generalErrorsSize = NSSize(width: detailWidth, height: 1110)
    private static let pluginControlsSize = NSSize(width: detailWidth, height: 1040)
    private static let pluginShortcutErrorSize = NSSize(width: detailWidth, height: 1080)
    private static let statisticsEmptySize = NSSize(width: detailWidth, height: 460)
    private static let statisticsFilledSize = SettingsFixture.detailSize
    private static let calculatorPageSize = NSSize(width: detailWidth, height: 360)
    private static let snippetPageSize = NSSize(width: detailWidth, height: 480)
    private static let emojiPageSize = SettingsFixture.detailSize

    private enum SnapshotAppearance: String, CaseIterable {
        case light
        case dark

        var appearanceName: NSAppearance.Name {
            switch self {
            case .light: .aqua
            case .dark: .darkAqua
            }
        }
    }

    // MARK: - Sidebar

    @Test("Sidebar with General missing-permissions badge and a disabled plugin dimmed")
    func sidebarBadgeAndDisabled() {
        verifySidebar(size: Self.sidebarSize) {
            let fixture = SettingsFixture(granted: [], disabled: ["calculator"], page: .general)
            fixture.navigation.page = nil
            #expect(fixture.navigation.page == nil)
            #expect(fixture.model.generalBadge == 2)
            #expect(!fixture.model.isEnabled(fixture.calculator))
            return fixture
        }
    }

    // MARK: - General

    @Test("General page with missing permissions")
    func generalMissingPermissions() {
        verifyDetail(size: Self.generalSize) {
            let fixture = SettingsFixture.make(.generalMissingPermissions)
            #expect(fixture.model.generalBadge == 2)
            #expect(fixture.model.missingPermissions == [.accessibility, .fullDiskAccess])
            return fixture
        }
    }

    @Test("General page with all permissions granted")
    func generalGrantedPermissions() {
        verifyDetail(size: Self.generalSize) {
            let fixture = SettingsFixture.make(.general)
            #expect(fixture.model.generalBadge == 0)
            #expect(fixture.model.missingPermissions.isEmpty)
            return fixture
        }
    }

    @Test("General page with shortcut error, login error and removed fixed input source")
    func generalShortcutAndLoginErrors() {
        verifyDetail(size: Self.generalErrorsSize) {
            let fixture = SettingsFixture.make(.generalErrors)
            #expect(fixture.model.shortcutError == "⌃⌥Space is used by another app.")
            #expect(fixture.model.loginError == "Operation not permitted")
            #expect(fixture.settings.launcherInputSource == .fixed("com.example.Removed"))
            return fixture
        }
    }

    // MARK: - Fake plugin pages

    @Test("Fake plugin page showing every plugin settings control kind")
    func fakePluginAllControls() {
        verifyDetail(size: Self.pluginControlsSize) {
            let fixture = SettingsFixture.make(.pluginControls)
            #expect(fixture.navigation.page == .plugin("clipboard"))
            #expect(fixture.model.isEnabled(fixture.clipboard))
            return fixture
        }
    }

    @Test("Fake plugin page with rejected view shortcut error")
    func fakePluginShortcutError() {
        verifyDetail(size: Self.pluginShortcutErrorSize) {
            let fixture = SettingsFixture.make(.pluginShortcutError)
            #expect(fixture.model.viewShortcutErrors["clipboard"] == "⌃⌥Space is already in use.")
            return fixture
        }
    }

    // MARK: - Statistics

    @Test("Statistics page with no recorded usage")
    func statisticsEmpty() {
        verifyDetail(size: Self.statisticsEmptySize) {
            let fixture = SettingsFixture.make(.statisticsEmpty)
            let content = fixture.statisticsState.content(plugins: fixture.plugins, stats: fixture.stats)
            #expect(content.topPlugins.isEmpty)
            #expect(content.itemSections.first?.rows.isEmpty == true)
            return fixture
        }
    }

    @Test("Statistics page with usage bars across plugins and items")
    func statisticsFilled() {
        verifyDetail(size: Self.statisticsFilledSize) {
            let fixture = SettingsFixture.make(.statisticsFilled)
            fixture.statisticsState.range = .all
            let content = fixture.statisticsState.content(plugins: fixture.plugins, stats: fixture.stats)
            #expect(content.topPlugins.map(\.count) == [10, 7, 1])
            #expect(content.itemSections.first?.rows.map(\.title) == ["Safari", "Notes"])
            return fixture
        }
    }

    // MARK: - Real plugin pages

    @Test("Real Calculator plugin settings page")
    func calculatorPlugin() {
        verifyRealPluginDetail(size: Self.calculatorPageSize) {
            let fixture = RealPluginSettingsFixture(page: .plugin("calculator"))
            #expect(fixture.model.title == "Calculator")
            return fixture
        }
    }

    @Test("Real Snippet plugin settings page with isolated database and preferences")
    func snippetPlugin() {
        verifyRealPluginDetail(size: Self.snippetPageSize) {
            let fixture = RealPluginSettingsFixture(page: .plugin("snippets"), granted: [])
            #expect(fixture.model.title == "Snippets")
            #expect(fixture.snippets.store.isAvailable)
            #expect(!fixture.model.isGranted(.accessibility))
            return fixture
        }
    }

    @Test("Real Emoji plugin settings page with in-memory recents and isolated preferences")
    func emojiPlugin() {
        verifyRealPluginDetail(size: Self.emojiPageSize) {
            let fixture = RealPluginSettingsFixture(page: .plugin("emoji"), granted: [.accessibility])
            fixture.emoji.recents.record("🔥", at: SettingsFixture.now)
            fixture.emoji.recents.record("❤️", at: SettingsFixture.now.addingTimeInterval(60))
            fixture.emoji.recents.record("🎉", at: SettingsFixture.now.addingTimeInterval(120))
            fixture.model.setViewShortcut(SettingsFixture.otherShortcut, "emoji")
            #expect(fixture.model.title == "Emoji")
            #expect(fixture.emoji.recents.entries.count == 3)
            #expect(fixture.model.isGranted(.accessibility))
            #expect(fixture.model.viewShortcut(for: fixture.emoji) == SettingsFixture.otherShortcut)
            return fixture
        }
    }

    // MARK: - Helpers

    private func verifySidebar(
        size: NSSize,
        filePath: StaticString = #filePath,
        testName: String = #function,
        sourceLocation: SourceLocation = #_sourceLocation,
        build: () -> SettingsFixture
    ) {
        for appearance in SnapshotAppearance.allCases {
            let fixture = build()
            let settingsView = fixture.view
            let host = hostColumn(
                size: size,
                appearance: appearance.appearanceName,
                rootView: SettingsTestColumn { settingsView.sidebar }
            )
            host.expectSnapshot(
                named: appearance.rawValue,
                scale: 2,
                filePath: filePath,
                testName: testName,
                sourceLocation: sourceLocation
            )
            host.expectNeverPresented(sourceLocation: sourceLocation)
            withExtendedLifetime(fixture) {}
        }
    }

    private func verifyDetail(
        size: NSSize,
        filePath: StaticString = #filePath,
        testName: String = #function,
        sourceLocation: SourceLocation = #_sourceLocation,
        build: () -> SettingsFixture
    ) {
        for appearance in SnapshotAppearance.allCases {
            let fixture = build()
            let settingsView = fixture.view
            let host = hostColumn(
                size: size,
                appearance: appearance.appearanceName,
                rootView: SettingsTestColumn { settingsView.detail }
            )
            host.expectSnapshot(
                named: appearance.rawValue,
                scale: 2,
                filePath: filePath,
                testName: testName,
                sourceLocation: sourceLocation
            )
            host.expectNeverPresented(sourceLocation: sourceLocation)
            withExtendedLifetime(fixture) {}
        }
    }

    private func verifyRealPluginDetail(
        size: NSSize,
        filePath: StaticString = #filePath,
        testName: String = #function,
        sourceLocation: SourceLocation = #_sourceLocation,
        build: () -> RealPluginSettingsFixture
    ) {
        for appearance in SnapshotAppearance.allCases {
            let fixture = build()
            let settingsView = fixture.view
            let host = hostColumn(
                size: size,
                appearance: appearance.appearanceName,
                rootView: SettingsTestColumn { settingsView.detail }
            )
            host.expectSnapshot(
                named: appearance.rawValue,
                scale: 2,
                filePath: filePath,
                testName: testName,
                sourceLocation: sourceLocation
            )
            host.expectNeverPresented(sourceLocation: sourceLocation)
            withExtendedLifetime(fixture) {}
        }
    }

    private func hostColumn<Content: View>(
        size: NSSize,
        appearance: NSAppearance.Name,
        rootView: Content
    ) -> OffscreenHost {
        let host = OffscreenHost(size: size, appearance: appearance)
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        NSAnimationContext.current.allowsImplicitAnimation = false
        defer { NSAnimationContext.endGrouping() }
        host.host(
            rootView: rootView
                .environment(\.locale, Self.enUSLocale)
                .environment(\.calendar, SettingsFixture.calendar)
                .environment(\.timeZone, Self.utcTimeZone)
                .transaction { $0.disablesAnimations = true }
        )
        host.settle(runLoopTurns: 3)
        return host
    }
}

/// Hosts real `CalculatorPlugin`, `SnippetPlugin`, and `EmojiPlugin` pages in `SettingsView`
/// using isolated `UserDefaults`, in-memory databases, fixed permissions, and isolated fakes.
@MainActor
private final class RealPluginSettingsFixture {
    let suiteName: String
    let defaults: UserDefaults
    let settings: AppSettings
    let calculator: CalculatorPlugin
    let snippets: SnippetPlugin
    let emoji: EmojiPlugin
    let stats: UsageStats
    let navigation: SettingsNavigation
    let permissions: Permissions
    let pluginState: PluginSettingsState
    let statisticsState: StatisticsSettingsState
    let model: SettingsModel

    var view: SettingsView { SettingsView(model: model) }

    init(page: SettingsPage, granted: Set<Permission> = Set(Permission.allCases)) {
        _ = NSApplication.shared
        let suiteName = "SwiftCastTests.SettingsSnapshot.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = AppSettings(defaults: defaults)
        let calculator = CalculatorPlugin()
        let snippets = SnippetPlugin(
            database: .inMemory(schema: SnippetPlugin.schema, migrations: SnippetPlugin.migrations)
        )
        let emoji = EmojiPlugin(
            database: .inMemory(schema: EmojiPlugin.schema),
            languages: []
        )
        let stats = UsageStats(
            database: SwiftCastPluginKit.Database.inMemory(schema: AppDatabase.schema),
            calendar: SettingsFixture.calendar
        )
        let navigation = SettingsNavigation()
        navigation.page = page
        let permissions = Permissions(check: { granted.contains($0) }, refreshesOnActivation: false)
        let pluginState = PluginSettingsState(pickFolders: { _ in [] })
        let statisticsState = StatisticsSettingsState(now: { SettingsFixture.now })
        let actions = SettingsActions(
            setShortcut: { shortcut in
                settings.shortcut = shortcut
                return nil
            },
            setRecording: { _ in },
            setViewShortcut: { shortcut, pluginID in
                settings.viewShortcuts[pluginID] = .some(shortcut)
                return nil
            },
            clearSearchHistory: {},
            clearUsage: {},
            clearStatistics: { stats.clear() }
        )
        let environment = SettingsEnvironment(
            launchAtLogin: { false },
            setLaunchAtLogin: { _ in },
            inputSourceOptions: {
                [
                    .init(id: "com.apple.keylayout.ABC", title: "ABC"),
                    .init(id: "com.apple.keylayout.German", title: "German"),
                ]
            },
            openPermissionSettings: { _ in },
            showLogs: {},
            appName: "SwiftCast",
            version: "1.0 (100)",
            appIcon: { SettingsFixture.appIcon }
        )

        self.suiteName = suiteName
        self.defaults = defaults
        self.settings = settings
        self.calculator = calculator
        self.snippets = snippets
        self.emoji = emoji
        self.stats = stats
        self.navigation = navigation
        self.permissions = permissions
        self.pluginState = pluginState
        self.statisticsState = statisticsState
        model = SettingsModel(
            settings: settings,
            plugins: [calculator, snippets, emoji],
            stats: stats,
            actions: actions,
            navigation: navigation,
            pluginState: pluginState,
            statisticsState: statisticsState,
            permissions: permissions,
            environment: environment
        )
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }
}
