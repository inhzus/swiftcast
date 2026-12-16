import AppKit
import SwiftCastCore
import SwiftCastPluginKit
import SwiftUI
@testable import SwiftCast

// MARK: - Fake plugin

/// A plugin whose Settings page, permissions and view shortcut are whatever a test sets. It
/// keeps its rows' values like a real plugin: `setSetting` updates the row it names.
@MainActor
final class SettingsFakePlugin: LauncherPlugin {
    let id: String
    var name: String
    var summary: String
    var icon: ResultIcon
    var viewTitle: String?
    var defaultViewShortcut: Shortcut?
    var tracksItemStatistics: Bool
    var permissions: [PermissionNeed]
    var sections: [SettingsSection]

    private(set) var setCalls: [SetCall] = []
    private(set) var performed: [String] = []

    struct SetCall: Equatable {
        var id: String
        var value: SettingsValue
    }

    init(id: String, name: String, summary: String = "", icon: ResultIcon = .symbol("puzzlepiece.fill"),
         viewTitle: String? = nil, defaultViewShortcut: Shortcut? = nil, tracksItemStatistics: Bool = false,
         permissions: [PermissionNeed] = [], sections: [SettingsSection] = []) {
        self.id = id
        self.name = name
        self.summary = summary
        self.icon = icon
        self.viewTitle = viewTitle
        self.defaultViewShortcut = defaultViewShortcut
        self.tracksItemStatistics = tracksItemStatistics
        self.permissions = permissions
        self.sections = sections
    }

    var sectionTitle: String { name }
    var resultLimit: Int { 5 }
    func results(for query: String) -> [ResultItem] { [] }
    func settingsSections() -> [SettingsSection] { sections }

    func setSetting(_ id: String, to value: SettingsValue) {
        setCalls.append(SetCall(id: id, value: value))
        sections = sections.map { section in
            var section = section
            section.rows = section.rows.map { row in
                guard row.id == id else { return row }
                var row = row
                switch (row.control, value) {
                case (.toggle, .bool(let isOn)):
                    row.control = .toggle(isOn)
                case (.choice(_, let options), .choice(let selected)):
                    row.control = .choice(selected: selected, options: options)
                case (.folders(let fixed, _, let prompt), .folders(let editable)):
                    row.control = .folders(fixed: fixed, editable: editable, addPrompt: prompt)
                case (.number(_, let range), .int(let number)):
                    row.control = .number(number, range: range)
                default:
                    break
                }
                return row
            }
            return section
        }
    }

    func performSettingsAction(_ id: String) {
        performed.append(id)
    }

    /// The current control of row `id`.
    func control(_ id: String) -> SettingsControl? {
        sections.lazy.flatMap(\.rows).first { $0.id == id }?.control
    }
}

// MARK: - Fakes for the app and the system

/// Everything Settings asks of the app and the system, recorded, with knobs for the answers.
@MainActor
final class SettingsFakes {
    enum Call: Equatable {
        case setShortcut(Shortcut)
        case setRecording(Bool)
        case setViewShortcut(Shortcut?, String)
        case clearSearchHistory
        case clearUsage
        case clearStatistics
        case setLaunchAtLogin(Bool)
        case openPermissionSettings(Permission)
        case showLogs
        case pickFolders(prompt: String)
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    var calls: [Call] = []
    /// Why the app shortcut can't be set; `nil` accepts it.
    var shortcutError: String?
    /// Why a view shortcut can't be set, by plugin ID; missing accepts it.
    var viewShortcutErrors: [String: String] = [:]
    var granted: Set<Permission> = []
    var loginItemEnabled = false
    /// Thrown by the login item change; `nil` lets it succeed.
    var loginFailure: Failure?
    var inputSources: [InputSourceSwitcher.Option] = [
        .init(id: "com.apple.keylayout.ABC", title: "ABC"),
        .init(id: "com.apple.keylayout.German", title: "German"),
    ]
    /// What the folder picker returns.
    var pickedFolders: [URL] = []
}

// MARK: - Fixture

/// A Settings window's model and view with deterministic state, fake plugins (one of every
/// plugin control kind), and fakes for the app and the system: isolated defaults, an in-memory
/// database, fixed permissions, login item, input sources, clock and app icon. Builds the same
/// pixels every time, for snapshots; `host…` puts a column in an `OffscreenHost`.
@MainActor
final class SettingsFixture {
    /// 2025-12-01 12:00 UTC: midday, so ranges don't depend on rounding at midnight.
    static let now = Date(timeIntervalSince1970: 1_764_590_400)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    static let detailSize = NSSize(width: SettingsWindowController.contentSize.width - SettingsWindowController.sidebarWidth,
                                   height: SettingsWindowController.contentSize.height)
    /// Tall enough to render an entire Settings page without clipping lower sections.
    static let fullDetailSize = NSSize(width: detailSize.width, height: 1100)
    static let sidebarSize = NSSize(width: SettingsWindowController.sidebarWidth,
                                    height: SettingsWindowController.contentSize.height)

    /// ⇧⌘Space; Space has a fixed name, unlike letters, which follow the keyboard layout.
    static let clipboardShortcut = Shortcut(keyCode: 49, modifiers: Shortcut.command | Shortcut.shift)
    /// ⌃⌥Space.
    static let otherShortcut = Shortcut(keyCode: 49, modifiers: Shortcut.control | Shortcut.option)

    let fakes: SettingsFakes
    let suiteName: String
    let defaults: UserDefaults
    let settings: AppSettings
    let clipboard: SettingsFakePlugin
    let apps: SettingsFakePlugin
    let calculator: SettingsFakePlugin
    let stats: UsageStats
    let navigation: SettingsNavigation
    let permissions: Permissions
    let pluginState: PluginSettingsState
    let statisticsState: StatisticsSettingsState
    let model: SettingsModel

    var plugins: [SettingsFakePlugin] { [clipboard, apps, calculator] }
    var view: SettingsView { SettingsView(model: model) }

    init(granted: Set<Permission> = [], disabled: Set<String> = [], page: SettingsPage = .general) {
        _ = NSApplication.shared
        let fakes = SettingsFakes()
        fakes.granted = granted
        let suiteName = "SwiftCastTests.Settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let settings = AppSettings(defaults: defaults)
        settings.disabledPlugins = disabled
        let clipboard = Self.makeClipboard()
        let apps = SettingsFakePlugin(
            id: "apps", name: "Applications", summary: "Open apps by name.",
            icon: .tile("square.grid.2x2.fill", .blue), tracksItemStatistics: true,
            permissions: [PermissionNeed(.fullDiskAccess, reason: "To find apps in protected folders")])
        let calculator = SettingsFakePlugin(
            id: "calculator", name: "Calculator", summary: "Work out sums as you type.",
            icon: .symbol("plus.forwardslash.minus"))
        let stats = UsageStats(database: SwiftCastPluginKit.Database.inMemory(schema: AppDatabase.schema),
                               calendar: Self.calendar)
        let navigation = SettingsNavigation()
        navigation.page = page
        let permissions = Permissions(check: { fakes.granted.contains($0) }, refreshesOnActivation: false)
        let pluginState = PluginSettingsState(pickFolders: { prompt in
            fakes.calls.append(.pickFolders(prompt: prompt))
            return fakes.pickedFolders
        })
        let statisticsState = StatisticsSettingsState(now: { SettingsFixture.now })
        let actions = SettingsActions(
            setShortcut: { shortcut in
                fakes.calls.append(.setShortcut(shortcut))
                if let error = fakes.shortcutError { return error }
                settings.shortcut = shortcut
                return nil
            },
            setRecording: { fakes.calls.append(.setRecording($0)) },
            setViewShortcut: { shortcut, pluginID in
                fakes.calls.append(.setViewShortcut(shortcut, pluginID))
                if let error = fakes.viewShortcutErrors[pluginID] { return error }
                settings.viewShortcuts[pluginID] = .some(shortcut)
                return nil
            },
            clearSearchHistory: { fakes.calls.append(.clearSearchHistory) },
            clearUsage: { fakes.calls.append(.clearUsage) },
            clearStatistics: {
                fakes.calls.append(.clearStatistics)
                stats.clear()
            }
        )
        let environment = SettingsEnvironment(
            launchAtLogin: { fakes.loginItemEnabled },
            setLaunchAtLogin: { enabled in
                fakes.calls.append(.setLaunchAtLogin(enabled))
                if let failure = fakes.loginFailure { throw failure }
                fakes.loginItemEnabled = enabled
            },
            inputSourceOptions: { fakes.inputSources },
            openPermissionSettings: { fakes.calls.append(.openPermissionSettings($0)) },
            showLogs: { fakes.calls.append(.showLogs) },
            appName: "SwiftCast",
            version: "1.0 (100)",
            appIcon: { SettingsFixture.appIcon }
        )
        self.fakes = fakes
        self.suiteName = suiteName
        self.defaults = defaults
        self.settings = settings
        self.clipboard = clipboard
        self.apps = apps
        self.calculator = calculator
        self.stats = stats
        self.navigation = navigation
        self.permissions = permissions
        self.pluginState = pluginState
        self.statisticsState = statisticsState
        model = SettingsModel(
            settings: settings, plugins: [clipboard, apps, calculator], stats: stats, actions: actions,
            navigation: navigation, pluginState: pluginState, statisticsState: statisticsState,
            permissions: permissions, environment: environment)
    }

    deinit {
        UserDefaults().removePersistentDomain(forName: suiteName)
    }

    /// Changes which permissions are granted, as coming back from System Settings does.
    func grant(_ granted: Set<Permission>) {
        fakes.granted = granted
        permissions.refresh()
    }

    // MARK: Statistics

    /// Uses on fixed days before `now`:
    ///
    /// | day ago | apps                  | clipboard | calculator |
    /// |---------|-----------------------|-----------|------------|
    /// | 0       | Safari ×3             | ×2        |            |
    /// | 2       | Safari ×1             |           | ×1         |
    /// | 10      | Notes ×4              |           |            |
    /// | 45      | Safari ×2             |           |            |
    /// | 200     |                       | ×5        |            |
    func fillStatistics() {
        record(apps, item: "safari", title: "Safari", daysAgo: 0, times: 3)
        record(apps, item: "safari", title: "Safari", daysAgo: 2, times: 1)
        record(apps, item: "notes", title: "Notes", daysAgo: 10, times: 4)
        record(apps, item: "safari", title: "Safari", daysAgo: 45, times: 2)
        record(clipboard, item: "entry", title: "Copied text", daysAgo: 0, times: 2)
        record(clipboard, item: "entry", title: "Copied text", daysAgo: 200, times: 5)
        record(calculator, item: "sum", title: "1+1", daysAgo: 2, times: 1)
    }

    func record(_ plugin: SettingsFakePlugin, item: String, title: String, daysAgo: Int, times: Int) {
        let day = Self.calendar.date(byAdding: .day, value: -daysAgo, to: Self.now)!
        let result = ResultItem(id: item, title: title, icon: .symbol("app.fill"), actions: [])
        for _ in 0..<times { stats.record(result, from: plugin, at: day) }
    }

    // MARK: Snapshot states

    /// Named states a snapshot can start from.
    enum Scenario: String, CaseIterable {
        /// General with every permission granted and nothing pending.
        case general
        /// General listing both permissions as not allowed; the sidebar badge shows 2.
        case generalMissingPermissions
        /// General with the shortcut and login errors showing, and a fixed input source
        /// that's no longer enabled.
        case generalErrors
        /// General after clearing history and usage.
        case generalCleared
        case statisticsEmpty
        case statisticsFilled
        /// The clipboard page: view shortcut, permission and every plugin control kind.
        case pluginControls
        /// The clipboard page with the plugin turned off.
        case pluginDisabled
        /// The clipboard page with its view shortcut rejected.
        case pluginShortcutError
    }

    static func make(_ scenario: Scenario) -> SettingsFixture {
        let all = Set(Permission.allCases)
        switch scenario {
        case .general:
            return SettingsFixture(granted: all)
        case .generalMissingPermissions:
            return SettingsFixture()
        case .generalErrors:
            let fixture = SettingsFixture(granted: all)
            fixture.settings.launcherInputSource = .fixed("com.example.Removed")
            fixture.fakes.shortcutError = "⌃⌥Space is used by another app."
            fixture.model.setShortcut(otherShortcut)
            fixture.fakes.loginFailure = .init(errorDescription: "Operation not permitted")
            fixture.model.setLaunchAtLogin(true)
            return fixture
        case .generalCleared:
            let fixture = SettingsFixture(granted: all)
            fixture.model.confirmClearHistory()
            fixture.model.confirmClearUsage()
            return fixture
        case .statisticsEmpty:
            return SettingsFixture(granted: all, page: .statistics)
        case .statisticsFilled:
            let fixture = SettingsFixture(granted: all, page: .statistics)
            fixture.fillStatistics()
            return fixture
        case .pluginControls:
            return SettingsFixture(page: .plugin("clipboard"))
        case .pluginDisabled:
            return SettingsFixture(granted: all, disabled: ["clipboard"], page: .plugin("clipboard"))
        case .pluginShortcutError:
            let fixture = SettingsFixture(granted: all, page: .plugin("clipboard"))
            fixture.fakes.viewShortcutErrors["clipboard"] = "⌃⌥Space is already in use."
            fixture.model.setViewShortcut(otherShortcut, "clipboard")
            return fixture
        }
    }

    // MARK: Hosting

    /// The page column, sized as in the window.
    func hostDetail(size: NSSize = SettingsFixture.detailSize,
                    appearance: NSAppearance.Name = .aqua) -> (host: OffscreenHost, root: NSView) {
        let host = OffscreenHost(size: size, appearance: appearance)
        let settingsView = self.view
        let root = host.host(rootView: SettingsTestColumn { settingsView.detail })
        host.settle(runLoopTurns: 3)
        return (host, root)
    }

    /// The sidebar column, sized as in the window.
    func hostSidebar(size: NSSize = SettingsFixture.sidebarSize,
                     appearance: NSAppearance.Name = .aqua) -> (host: OffscreenHost, root: NSView) {
        let host = OffscreenHost(size: size, appearance: appearance)
        let settingsView = self.view
        let root = host.host(rootView: SettingsTestColumn { settingsView.sidebar })
        host.settle(runLoopTurns: 3)
        return (host, root)
    }

    /// A flat purple tile in place of the app's icon, which differs between builds.
    static let appIcon: NSImage = {
        let size = NSSize(width: 64, height: 64)
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(srgbRed: 0.45, green: 0.3, blue: 0.85, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 4, y: 4, width: 56, height: 56), xRadius: 13, yRadius: 13).fill()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(bitmap)
        return image
    }()

    private static func makeClipboard() -> SettingsFakePlugin {
        SettingsFakePlugin(
            id: "clipboard", name: "Clipboard", summary: "Search what you copied.",
            icon: .symbol("doc.on.clipboard.fill"), viewTitle: "Clipboard History",
            defaultViewShortcut: clipboardShortcut,
            permissions: [PermissionNeed(.accessibility, reason: "To paste entries into the app you're in")],
            sections: [
                SettingsSection("History", footer: "Kept only on this Mac.", rows: [
                    SettingsRow(id: "images", title: "Keep images", control: .toggle(true)),
                    SettingsRow(id: "retention", title: "Keep for", detail: "Older entries are deleted.",
                                control: .choice(selected: "week", options: [
                                    SettingsOption(id: "day", label: "A Day"),
                                    SettingsOption(id: "week", label: "A Week"),
                                    SettingsOption(id: "month", label: "A Month"),
                                ])),
                    SettingsRow(id: "limit", title: "Most entries", control: .number(100, range: 10...500)),
                    SettingsRow(id: "size", title: "Size on disk", control: .value("12 MB")),
                ]),
                SettingsSection("Folders", rows: [
                    SettingsRow(id: "folders", title: "Folders", control: .folders(
                        fixed: [URL(fileURLWithPath: "/Applications")],
                        editable: [URL(fileURLWithPath: "/Library")],
                        addPrompt: "Choose folders to watch")),
                ]),
                SettingsSection(rows: [
                    SettingsRow(id: "reindex", title: "Index", control: .button("Rebuild")),
                    SettingsRow(id: "clear", title: "History", control: .button(
                        "Clear All…", confirmation: SettingsConfirmation(
                            title: "Clear clipboard history?", message: "Entries can't be brought back.",
                            action: "Clear", destructive: true))),
                    SettingsRow(id: "export", title: "Export", control: .button("Export…", enabled: false)),
                ]),
            ])
    }
}

/// Builds a Settings column in `body`, as the window's own column does, so the page follows
/// the model.
struct SettingsTestColumn<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
    }
}

// MARK: - View lookups

extension NSView {
    /// Every view of type `T` below this one, depth first, in subview order.
    func allDescendants<T: NSView>(ofType type: T.Type) -> [T] {
        var found: [T] = []
        for subview in subviews {
            if let match = subview as? T { found.append(match) }
            found += subview.allDescendants(ofType: type)
        }
        return found
    }

    /// The first button titled `title` below this one.
    func button(titled title: String) -> NSButton? {
        allDescendants(ofType: NSButton.self).first { $0.title == title }
    }

    /// The first pop-up button that offers `item` below this one.
    func popUp(offering item: String) -> NSPopUpButton? {
        allDescendants(ofType: NSPopUpButton.self).first { $0.itemTitles.contains(item) }
    }
}

extension NSControl {
    /// Sends the control's action as a user's change would, without a tracking loop.
    func sendOwnAction() {
        sendAction(action, to: target)
    }
}

/// Lets queued main-actor work (such as `Task { @MainActor in }`) and run-loop work run until
/// `condition` holds or `turns` run out.
@MainActor
func settle(until condition: () -> Bool, turns: Int = 50) async -> Bool {
    for _ in 0..<turns {
        if condition() { return true }
        await Task.yield()
        spinMainRunLoopOnce()
    }
    return condition()
}

/// Lets queued main-actor work (including `DispatchQueue.main.async`) and `host`'s layout and
/// display pass run until `condition` holds or `turns` run out.
@MainActor
func settle(_ host: OffscreenHost, until condition: () -> Bool, turns: Int = 50) async -> Bool {
    for _ in 0..<turns {
        if condition() { return true }
        await Task.yield()
        host.settle(runLoopTurns: 1)
    }
    return condition()
}

/// Runs one non-blocking pass of the main run loop. Synchronous because
/// `RunLoop.run(mode:before:)` is unavailable from async contexts.
@MainActor
private func spinMainRunLoopOnce() {
    _ = RunLoop.main.run(mode: .default, before: .now)
}
