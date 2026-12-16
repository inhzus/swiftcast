import AppKit
import ServiceManagement
import SwiftCastCore
import SwiftCastPluginKit
import SwiftUI

/// What the Settings window asks the app to do; supplied by `AppDelegate`.
@MainActor
struct SettingsActions {
    /// Registers `shortcut` as the global hotkey, or returns why it can't be used.
    var setShortcut: (Shortcut) -> String?
    /// Suspends the global hotkeys while the recorder listens, and restores them afterwards.
    var setRecording: (Bool) -> Void
    /// Sets, or with `nil` turns off, the global hotkey that opens a plugin's view (by
    /// plugin ID), or returns why it can't be used.
    var setViewShortcut: (Shortcut?, String) -> String?
    var clearSearchHistory: () -> Void
    var clearUsage: () -> Void
    var clearStatistics: () -> Void
}

/// What Settings reads from and does to the system outside the app. `live` in the app; tests
/// pass fakes so nothing touches login items, input sources, Finder or the app's bundle.
@MainActor
struct SettingsEnvironment {
    /// Whether SwiftCast is a login item.
    var launchAtLogin: @MainActor () -> Bool
    /// Adds or removes SwiftCast as a login item.
    var setLaunchAtLogin: @MainActor (Bool) throws -> Void
    /// The enabled keyboard input sources.
    var inputSourceOptions: @MainActor () -> [InputSourceSwitcher.Option]
    /// Opens a permission's list in System Settings.
    var openPermissionSettings: @MainActor (Permission) -> Void
    /// Reveals the log file in Finder.
    var showLogs: @MainActor () -> Void
    /// "SwiftCast", or "SwiftCast Dev" for a dev build.
    var appName: String
    var version: String
    var appIcon: @MainActor () -> NSImage

    static var live: SettingsEnvironment {
        SettingsEnvironment(
            launchAtLogin: { SMAppService.mainApp.status == .enabled },
            setLaunchAtLogin: { enabled in
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            },
            inputSourceOptions: { InputSourceSwitcher.options() },
            openPermissionSettings: { Permissions.openSettings(for: $0) },
            showLogs: {
                // Reveals the log file, or its folder before anything was logged.
                Log.file.flush()
                let file = Log.file.currentURL
                if FileManager.default.fileExists(atPath: file.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } else {
                    NSWorkspace.shared.open(Log.file.directory.deletingLastPathComponent())
                }
            },
            appName: Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "SwiftCast",
            version: {
                let info = Bundle.main.infoDictionary
                guard let short = info?["CFBundleShortVersionString"] as? String else { return "Development build" }
                return "\(short) (\(info?["CFBundleVersion"] as? String ?? "?"))"
            }(),
            appIcon: { NSApp.applicationIconImage }
        )
    }
}

/// A page in the Settings sidebar.
enum SettingsPage: Hashable {
    case general
    case statistics
    case plugin(String)
}

/// Which page Settings shows; the app sets it to open Settings at a page.
@MainActor
@Observable
final class SettingsNavigation {
    var page: SettingsPage? = .general
}

/// What the Settings window shows and does, apart from drawing it: the window's own UI state
/// and every action its controls take. An observable object rather than `@State`, which is a
/// macro whose plugin ships only with Xcode, not the Command Line Tools this project builds with.
@MainActor
@Observable
final class SettingsModel {
    @ObservationIgnored let settings: AppSettings
    /// Each gets a page, in registry order.
    @ObservationIgnored let plugins: [any LauncherPlugin]
    /// Read by the Statistics page.
    @ObservationIgnored let stats: UsageStats
    @ObservationIgnored let actions: SettingsActions
    @ObservationIgnored let navigation: SettingsNavigation
    @ObservationIgnored let permissions: Permissions
    @ObservationIgnored let environment: SettingsEnvironment
    @ObservationIgnored let pluginState: PluginSettingsState
    @ObservationIgnored let statisticsState: StatisticsSettingsState

    var shortcutError: String?
    /// Why a plugin's view shortcut couldn't be set, by plugin ID.
    var viewShortcutErrors: [String: String] = [:]
    var launchAtLogin: Bool
    var loginError: String?
    var confirmingClearHistory = false
    var historyCleared = false
    var confirmingClearUsage = false
    var usageCleared = false

    init(settings: AppSettings, plugins: [any LauncherPlugin], stats: UsageStats, actions: SettingsActions,
         navigation: SettingsNavigation, pluginState: PluginSettingsState,
         statisticsState: StatisticsSettingsState = StatisticsSettingsState(),
         permissions: Permissions = .shared, environment: SettingsEnvironment = .live) {
        self.settings = settings
        self.plugins = plugins
        self.stats = stats
        self.actions = actions
        self.navigation = navigation
        self.pluginState = pluginState
        self.statisticsState = statisticsState
        self.permissions = permissions
        self.environment = environment
        launchAtLogin = environment.launchAtLogin()
    }

    /// Forgets what the last visit did, such as "Cleared" on a button, for the next opening.
    func resetTransientState() {
        historyCleared = false
        usageCleared = false
    }

    // MARK: Navigation

    var page: SettingsPage { navigation.page ?? .general }

    func plugin(id: String) -> (any LauncherPlugin)? {
        plugins.first { $0.id == id }
    }

    /// The shown page's name, for the window title.
    var title: String {
        switch page {
        case .general: "General"
        case .statistics: "Statistics"
        case .plugin(let id): plugin(id: id)?.name ?? "Settings"
        }
    }

    // MARK: Plugins and permissions

    func isEnabled(_ plugin: any LauncherPlugin) -> Bool {
        !settings.disabledPlugins.contains(plugin.id)
    }

    func setEnabled(_ enabled: Bool, _ id: String) {
        if enabled {
            settings.disabledPlugins.remove(id)
        } else {
            settings.disabledPlugins.insert(id)
        }
    }

    var enabledPlugins: [any LauncherPlugin] {
        plugins.filter(isEnabled)
    }

    /// Permissions enabled plugins need, for the General page.
    var permissionNeeds: [Permissions.Need] {
        Permissions.needs(of: enabledPlugins)
    }

    /// Permissions enabled plugins need that SwiftCast doesn't have.
    var missingPermissions: [Permission] {
        permissionNeeds.map(\.permission).filter { !permissions.isGranted($0) }
    }

    /// The count on General in the sidebar.
    var generalBadge: Int { missingPermissions.count }

    func isGranted(_ permission: Permission) -> Bool {
        permissions.isGranted(permission)
    }

    func openSettings(for permission: Permission) {
        environment.openPermissionSettings(permission)
    }

    // MARK: Shortcuts

    func setShortcut(_ shortcut: Shortcut) {
        shortcutError = actions.setShortcut(shortcut)
    }

    func resetShortcut() { setShortcut(.default) }

    var canResetShortcut: Bool { settings.shortcut != .default }

    func setRecording(_ recording: Bool) {
        actions.setRecording(recording)
    }

    func viewShortcut(for plugin: any LauncherPlugin) -> Shortcut? {
        settings.viewShortcut(for: plugin)
    }

    func setViewShortcut(_ shortcut: Shortcut?, _ pluginID: String) {
        viewShortcutErrors[pluginID] = actions.setViewShortcut(shortcut, pluginID)
    }

    func clearViewShortcut(_ plugin: any LauncherPlugin) { setViewShortcut(nil, plugin.id) }
    func resetViewShortcut(_ plugin: any LauncherPlugin) { setViewShortcut(plugin.defaultViewShortcut, plugin.id) }
    func canClearViewShortcut(_ plugin: any LauncherPlugin) -> Bool { viewShortcut(for: plugin) != nil }
    func canResetViewShortcut(_ plugin: any LauncherPlugin) -> Bool {
        viewShortcut(for: plugin) != plugin.defaultViewShortcut
    }

    // MARK: General

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try environment.setLaunchAtLogin(enabled)
            loginError = nil
            Log.info("launch at login turned \(enabled ? "on" : "off")", category: "settings")
        } catch {
            loginError = error.localizedDescription
            Log.error("can't turn launch at login \(enabled ? "on" : "off") (\(error))", category: "settings")
        }
        launchAtLogin = environment.launchAtLogin()
    }

    /// The enabled input sources, plus the chosen one if it has since been turned off, so the
    /// picker still shows it.
    var inputSourceOptions: [InputSourceSwitcher.Option] {
        var options = environment.inputSourceOptions()
        if case .fixed(let chosen) = settings.launcherInputSource, !options.contains(where: { $0.id == chosen }) {
            options.append(.init(id: chosen, title: chosen))
        }
        return options
    }

    /// Choices for how long a closed panel keeps its search.
    static let restoreChoices: [(label: String, seconds: TimeInterval)] = [
        ("Never", 0), ("15 seconds", 15), ("30 seconds", 30), ("1 minute", 60),
        ("2 minutes", 120), ("5 minutes", 300), ("10 minutes", 600),
    ]

    func showLogs() { environment.showLogs() }

    // MARK: Clearing

    func requestClearHistory() { confirmingClearHistory = true }

    func confirmClearHistory() {
        actions.clearSearchHistory()
        confirmingClearHistory = false
        historyCleared = true
    }

    func requestClearUsage() { confirmingClearUsage = true }

    func confirmClearUsage() {
        actions.clearUsage()
        confirmingClearUsage = false
        usageCleared = true
    }

    func confirmClearStatistics() {
        actions.clearStatistics()
        statisticsState.confirmingClear = false
    }

    /// A plugin's tile color, the same on every launch for the same id.
    static func tint(for id: String) -> Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .green, .teal]
        let hash = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[hash % palette.count]
    }
}

/// Settings, System Settings–style: General, then a page per plugin where it can be turned
/// on and off and shows its own settings. `SettingsWindowController` hosts `sidebar` and
/// `detail` in the columns of an AppKit split view, which floats the sidebar as glass; a
/// SwiftUI `NavigationSplitView` in a hosting controller doesn't.
@MainActor
struct SettingsView {
    @Bindable var model: SettingsModel

    init(model: SettingsModel) {
        self.model = model
    }

    init(settings: AppSettings, plugins: [any LauncherPlugin], stats: UsageStats, actions: SettingsActions,
         navigation: SettingsNavigation, pluginState: PluginSettingsState) {
        self.init(model: SettingsModel(settings: settings, plugins: plugins, stats: stats, actions: actions,
                                       navigation: navigation, pluginState: pluginState))
    }

    /// Forgets what the last visit did, such as "Cleared" on a button, for the next opening.
    func resetTransientState() {
        model.resetTransientState()
    }

    var sidebar: some View {
        List(selection: Bindable(model.navigation).page) {
            Label {
                Text("General")
            } icon: {
                IconTile(icon: .symbol("gearshape.fill"), tint: .gray, size: 22)
            }
            // Counts permissions enabled features need but don't have.
            .badge(model.generalBadge)
            .tag(SettingsPage.general)
            Label {
                Text("Statistics")
            } icon: {
                IconTile(icon: .symbol("chart.bar.fill"), tint: .orange, size: 22)
            }
            .tag(SettingsPage.statistics)
            Section("Plugins") {
                ForEach(model.plugins.indices, id: \.self) { index in
                    let plugin = model.plugins[index]
                    Label {
                        Text(plugin.name)
                    } icon: {
                        IconTile(icon: plugin.icon, tint: SettingsModel.tint(for: plugin.id), size: 22)
                    }
                    .opacity(model.isEnabled(plugin) ? 1 : 0.5)
                    .tag(SettingsPage.plugin(plugin.id))
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    var detail: some View {
        switch model.page {
        case .general:
            generalPage
        case .statistics:
            StatisticsSettingsView(plugins: model.plugins, stats: model.stats, state: model.statisticsState,
                                   tint: SettingsModel.tint(for:), clear: { model.confirmClearStatistics() })
        case .plugin(let id):
            if let plugin = model.plugin(id: id) {
                pluginPage(plugin)
            }
        }
    }

    /// The shown page's name, for the window title.
    var title: String { model.title }

    var shortcutResetButton: SettingsButtonControl {
        SettingsButtonControl(title: "Reset", isEnabled: model.canResetShortcut) {
            model.resetShortcut()
        }
    }

    var restorePicker: SettingsPickerControl<TimeInterval> {
        SettingsPickerControl(
            selection: Bindable(model.settings).restoreInterval,
            options: SettingsModel.restoreChoices.map {
                SettingsPickerOption(selection: $0.seconds, label: $0.label)
            }
        )
    }

    var inputSourcePicker: SettingsPickerControl<LauncherInputSource> {
        let fixedOptions: [SettingsPickerOption<LauncherInputSource>] = model.inputSourceOptions.map {
            SettingsPickerOption(selection: .fixed($0.id), label: $0.title)
        }
        let options: [SettingsPickerOption<LauncherInputSource>] = [
            SettingsPickerOption(selection: .unchanged, label: "Don't change"),
            SettingsPickerOption(selection: .lastUsed, label: "Last used in launcher"),
        ] + fixedOptions
        return SettingsPickerControl(
            selection: Bindable(model.settings).launcherInputSource,
            options: options
        )
    }

    var permissionOpenButtons: [SettingsButtonControl] {
        model.permissionNeeds.compactMap { permissionRow(for: $0).openButton }
    }

    var clearSearchHistoryButton: SettingsButtonControl {
        SettingsButtonControl(
            title: model.historyCleared ? "Cleared" : "Clear…",
            isEnabled: !model.historyCleared
        ) {
            model.requestClearHistory()
        }
    }

    var clearUsageButton: SettingsButtonControl {
        SettingsButtonControl(
            title: model.usageCleared ? "Cleared" : "Clear…",
            isEnabled: !model.usageCleared
        ) {
            model.requestClearUsage()
        }
    }

    var clearHistoryButtons: [SettingsButtonControl] {
        [clearSearchHistoryButton, clearUsageButton]
    }

    var showLogsButton: SettingsButtonControl {
        SettingsButtonControl(title: "Show in Finder") {
            model.showLogs()
        }
    }

    func viewShortcutClearButton(for plugin: any LauncherPlugin) -> SettingsButtonControl {
        SettingsButtonControl(title: "Clear", isEnabled: model.canClearViewShortcut(plugin)) {
            model.clearViewShortcut(plugin)
        }
    }

    func viewShortcutResetButton(for plugin: any LauncherPlugin) -> SettingsButtonControl {
        SettingsButtonControl(title: "Reset", isEnabled: model.canResetViewShortcut(plugin)) {
            model.resetViewShortcut(plugin)
        }
    }

    func pluginSections(for plugin: any LauncherPlugin) -> PluginSettingsSections {
        PluginSettingsSections(plugin: plugin, state: model.pluginState)
    }

    private func permissionRow(for need: Permissions.Need) -> PermissionRow {
        PermissionRow(permission: need.permission, uses: need.uses,
                      granted: model.isGranted(need.permission),
                      open: { model.openSettings(for: need.permission) })
    }

    private var generalPage: some View {
        let needs = model.permissionNeeds
        let restore = restorePicker
        let inputSource = inputSourcePicker
        return Form {
            PageHeader(title: model.environment.appName, subtitle: model.environment.version) {
                Image(nsImage: model.environment.appIcon()).resizable().frame(width: 64, height: 64)
            }

            if !needs.isEmpty {
                Section {
                    ForEach(needs, id: \.permission) { need in
                        permissionRow(for: need)
                    }
                } header: {
                    Text("Permissions")
                } footer: {
                    Text("Features you turned on need these. Grant them in System Settings → Privacy & Security; a feature without its permission does less or nothing.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Section {
                LabeledContent("Open SwiftCast") {
                    HStack {
                        ShortcutRecorder(
                            shortcut: model.settings.shortcut,
                            onRecord: { model.setShortcut($0) },
                            onRecordingChange: { model.setRecording($0) }
                        )
                        .fixedSize()
                        shortcutResetButton.view
                    }
                }
                if let shortcutError = model.shortcutError {
                    ErrorText(shortcutError)
                }
                Picker("Keep last search for", selection: restore.selection) {
                    ForEach(restore.options, id: \.selection) { option in
                        Text(option.label).tag(option.selection)
                    }
                }
                Picker(selection: inputSource.selection) {
                    ForEach(Array(inputSource.options.prefix(2)), id: \.selection) { option in
                        Text(option.label).tag(option.selection)
                    }
                    Divider()
                    ForEach(Array(inputSource.options.dropFirst(2)), id: \.selection) { option in
                        Text(option.label).tag(option.selection)
                    }
                } label: {
                    Text("Input source")
                    Text("What to type the search in while the launcher is open.")
                }
                // A closure, not `set: setLaunchAtLogin`: Swift 6.3 crashes emitting the
                // reabstraction thunk for a method reference here.
                Toggle("Launch at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                if let loginError = model.loginError {
                    ErrorText(loginError)
                }
            }

            Section("History") {
                LabeledContent {
                    clearSearchHistoryButton.view
                } label: {
                    Text("Search history")
                    Text("Searches you acted on, which ↑ and ↓ step through in an empty field.")
                }
                LabeledContent {
                    clearUsageButton.view
                } label: {
                    Text("Usage")
                    Text("Ranks the results you pick most first.")
                }
                .alert("Clear usage?", isPresented: $model.confirmingClearUsage) {
                    Button("Clear", role: .destructive) { model.confirmClearUsage() }
                } message: {
                    Text("Results go back to being ranked only by how well they match.")
                }
            }

            Section("About") {
                LabeledContent("Source code") {
                    Link("github.com/inhzus/swiftcast", destination: URL(string: "https://github.com/inhzus/swiftcast")!)
                }
                LabeledContent("Logs") {
                    showLogsButton.view
                }
            }
        }
        .formStyle(.grouped)
        .alert("Clear search history?", isPresented: $model.confirmingClearHistory) {
            Button("Clear", role: .destructive) { model.confirmClearHistory() }
        } message: {
            Text("↑ and ↓ will have no past searches to step through.")
        }
    }

    private func pluginPage(_ plugin: any LauncherPlugin) -> some View {
        Form {
            PageHeader(title: plugin.name, subtitle: plugin.summary) {
                IconTile(icon: plugin.icon, tint: SettingsModel.tint(for: plugin.id), size: 64)
            }
            Section {
                Toggle("Enabled", isOn: Binding(
                    get: { model.isEnabled(plugin) },
                    set: { model.setEnabled($0, plugin.id) }
                ))
                ForEach(Permissions.needs(of: [plugin]), id: \.permission) { need in
                    PermissionRow(permission: need.permission, uses: need.uses,
                                  granted: model.isGranted(need.permission), showsFeature: false,
                                  open: { model.openSettings(for: need.permission) })
                }
            }
            if let viewTitle = plugin.viewTitle {
                Section {
                    LabeledContent("Open \(viewTitle)") {
                        HStack {
                            ShortcutRecorder(
                                shortcut: model.viewShortcut(for: plugin),
                                onRecord: { model.setViewShortcut($0, plugin.id) },
                                onRecordingChange: { model.setRecording($0) }
                            )
                            .fixedSize()
                            viewShortcutClearButton(for: plugin).view
                            viewShortcutResetButton(for: plugin).view
                        }
                    }
                    if let error = model.viewShortcutErrors[plugin.id] {
                        ErrorText(error)
                    }
                }
            }
            pluginSections(for: plugin)
        }
        .formStyle(.grouped)
    }
}

/// A SwiftUI button's title, enabled state and action, shared between the view that draws it
/// and tests that drive it directly when SwiftUI doesn't back it with an `NSButton`.
@MainActor
struct SettingsButtonControl {
    let title: String
    let isEnabled: Bool
    let action: @MainActor () -> Void

    init(title: String, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.isEnabled = isEnabled
        self.action = action
    }

    /// Runs `action` when enabled, matching `.disabled(!isEnabled)` on the SwiftUI `Button`.
    func press() {
        guard isEnabled else { return }
        action()
    }

    var view: some View {
        Button(title) { action() }
            .disabled(!isEnabled)
    }
}

/// An option offered by a SwiftUI `Picker`.
struct SettingsPickerOption<Selection: Hashable>: Equatable {
    let selection: Selection
    let label: String
}

/// A SwiftUI `Picker`'s selection binding and options, shared between the view that draws it
/// and tests that drive it directly when SwiftUI doesn't back it with an `NSPopUpButton`.
@MainActor
struct SettingsPickerControl<Selection: Hashable> {
    let selection: Binding<Selection>
    let options: [SettingsPickerOption<Selection>]

    var selectedOption: SettingsPickerOption<Selection>? {
        options.first { $0.selection == selection.wrappedValue }
    }

    var selectedLabel: String? { selectedOption?.label }

    @discardableResult
    func select(label: String) -> Bool {
        guard let option = options.first(where: { $0.label == label }) else { return false }
        selection.wrappedValue = option.selection
        return true
    }
}

/// A System Settings–style icon: a white symbol on a colored rounded square, or an app's own
/// icon, which already has its shape.
struct IconTile: View {
    let icon: ResultIcon
    let tint: Color
    let size: CGFloat

    var body: some View {
        switch icon {
        case .file(let path):
            Image(nsImage: IconCache.shared.icon(for: path))
                .resizable()
                .frame(width: size, height: size)
        case .symbol(let name):
            tile(name, tint)
        case .tile(let name, let tint):
            tile(name, Color(nsColor: tint.color))
        }
    }

    private func tile(_ name: String, _ tint: Color) -> some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: name)
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundStyle(.white)
            }
            // App icons are drawn inset in their canvas; match their visual size.
            .padding(size * 0.08)
            .frame(width: size, height: size)
    }
}

/// The card at the top of a page with its large icon, title and subtitle.
private struct PageHeader<Icon: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let icon: Icon

    var body: some View {
        Section {
            VStack(spacing: 6) {
                icon
                Text(title).font(.title2.bold())
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

/// A permission features need: whether SwiftCast has it, which features use it and why, and a
/// button to grant it in System Settings.
private struct PermissionRow: View {
    let permission: Permission
    let uses: [Permissions.Need.Use]
    let granted: Bool
    /// Names the feature before each reason; off on a plugin's own page.
    var showsFeature = true
    let open: () -> Void

    var openButton: SettingsButtonControl? {
        guard !granted else { return nil }
        return SettingsButtonControl(title: "Open System Settings…") { open() }
    }

    var body: some View {
        LabeledContent {
            if let openButton {
                HStack {
                    Label("Not allowed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    openButton.view
                }
            } else {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        } label: {
            Text(permission.name)
            Text(uses.map { showsFeature ? "\($0.plugin): \($0.reason)." : "\($0.reason)." }
                .joined(separator: "\n"))
        }
    }
}

/// An inline error under the control it's about.
private struct ErrorText: View {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
    }
}
