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

/// The window's own UI state. An observable object rather than `@State`, which is a macro
/// whose plugin ships only with Xcode, not the Command Line Tools this project builds with.
@MainActor
@Observable
private final class SettingsViewState {
    var shortcutError: String?
    /// Why a plugin's view shortcut couldn't be set, by plugin ID.
    var viewShortcutErrors: [String: String] = [:]
    var launchAtLogin = SMAppService.mainApp.status == .enabled
    var loginError: String?
    var confirmingClear = false
    var historyCleared = false
    var confirmingClearUsage = false
    var usageCleared = false
}

/// Settings, System Settings–style: General, then a page per plugin where it can be turned
/// on and off and shows its own settings. `SettingsWindowController` hosts `sidebar` and
/// `detail` in the columns of an AppKit split view, which floats the sidebar as glass; a
/// SwiftUI `NavigationSplitView` in a hosting controller doesn't.
@MainActor
struct SettingsView {
    @Bindable var settings: AppSettings
    /// Each gets a page, in registry order.
    let plugins: [any LauncherPlugin]
    /// Read by the Statistics page.
    let stats: UsageStats
    let actions: SettingsActions
    @Bindable var navigation: SettingsNavigation
    @Bindable private var permissions = Permissions.shared
    @Bindable private var state = SettingsViewState()
    @Bindable var pluginState: PluginSettingsState
    @Bindable private var statisticsState = StatisticsSettingsState()

    /// Forgets what the last visit did, such as "Cleared" on a button, for the next opening.
    func resetTransientState() {
        state.historyCleared = false
        state.usageCleared = false
    }

    var sidebar: some View {
        List(selection: $navigation.page) {
            Label {
                Text("General")
            } icon: {
                IconTile(icon: .symbol("gearshape.fill"), tint: .gray, size: 22)
            }
            // Counts permissions enabled features need but don't have.
            .badge(missingPermissions.count)
            .tag(SettingsPage.general)
            Label {
                Text("Statistics")
            } icon: {
                IconTile(icon: .symbol("chart.bar.fill"), tint: .orange, size: 22)
            }
            .tag(SettingsPage.statistics)
            Section("Plugins") {
                ForEach(plugins.indices, id: \.self) { index in
                    let plugin = plugins[index]
                    Label {
                        Text(plugin.name)
                    } icon: {
                        IconTile(icon: plugin.icon, tint: Self.tint(for: plugin.id), size: 22)
                    }
                    .opacity(isEnabled(plugin) ? 1 : 0.5)
                    .tag(SettingsPage.plugin(plugin.id))
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    var detail: some View {
        switch navigation.page ?? .general {
        case .general:
            generalPage
        case .statistics:
            StatisticsSettingsView(plugins: plugins, stats: stats, state: statisticsState,
                                   tint: Self.tint(for:), clear: actions.clearStatistics)
        case .plugin(let id):
            if let plugin = plugins.first(where: { $0.id == id }) {
                pluginPage(plugin)
            }
        }
    }

    /// The shown page's name, for the window title.
    var title: String {
        switch navigation.page ?? .general {
        case .general: "General"
        case .statistics: "Statistics"
        case .plugin(let id): plugins.first { $0.id == id }?.name ?? "Settings"
        }
    }

    private var generalPage: some View {
        Form {
            PageHeader(title: Self.appName, subtitle: Self.version) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            }

            let needs = Permissions.needs(of: enabledPlugins)
            if !needs.isEmpty {
                Section {
                    ForEach(needs, id: \.permission) { need in
                        PermissionRow(permission: need.permission, uses: need.uses,
                                      granted: permissions.isGranted(need.permission))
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
                            shortcut: settings.shortcut,
                            onRecord: setShortcut,
                            onRecordingChange: actions.setRecording
                        )
                        .fixedSize()
                        Button("Reset") { setShortcut(.default) }
                            .disabled(settings.shortcut == .default)
                    }
                }
                if let shortcutError = state.shortcutError {
                    ErrorText(shortcutError)
                }
                Picker("Keep last search for", selection: $settings.restoreInterval) {
                    ForEach(Self.restoreChoices, id: \.seconds) { choice in
                        Text(choice.label).tag(choice.seconds)
                    }
                }
                Picker(selection: $settings.launcherInputSource) {
                    Text("Don't change").tag(LauncherInputSource.unchanged)
                    Text("Last used in launcher").tag(LauncherInputSource.lastUsed)
                    Divider()
                    ForEach(inputSourceOptions, id: \.id) { option in
                        Text(option.title).tag(LauncherInputSource.fixed(option.id))
                    }
                } label: {
                    Text("Input source")
                    Text("What to type the search in while the launcher is open.")
                }
                // A closure, not `set: setLaunchAtLogin`: Swift 6.3 crashes emitting the
                // reabstraction thunk for a method reference here.
                Toggle("Launch at login", isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                ))
                if let loginError = state.loginError {
                    ErrorText(loginError)
                }
            }

            Section("History") {
                LabeledContent {
                    Button(state.historyCleared ? "Cleared" : "Clear…") { state.confirmingClear = true }
                        .disabled(state.historyCleared)
                } label: {
                    Text("Search history")
                    Text("Searches you acted on, which ↑ and ↓ step through in an empty field.")
                }
                LabeledContent {
                    Button(state.usageCleared ? "Cleared" : "Clear…") { state.confirmingClearUsage = true }
                        .disabled(state.usageCleared)
                } label: {
                    Text("Usage")
                    Text("Ranks the results you pick most first.")
                }
                .alert("Clear usage?", isPresented: $state.confirmingClearUsage) {
                    Button("Clear", role: .destructive) {
                        actions.clearUsage()
                        state.usageCleared = true
                    }
                } message: {
                    Text("Results go back to being ranked only by how well they match.")
                }
            }

            Section("About") {
                LabeledContent("Source code") {
                    Link("github.com/inhzus/swiftcast", destination: URL(string: "https://github.com/inhzus/swiftcast")!)
                }
                LabeledContent("Logs") {
                    Button("Show in Finder") { showLogs() }
                }
            }
        }
        .formStyle(.grouped)
        .alert("Clear search history?", isPresented: $state.confirmingClear) {
            Button("Clear", role: .destructive) {
                actions.clearSearchHistory()
                state.historyCleared = true
            }
        } message: {
            Text("↑ and ↓ will have no past searches to step through.")
        }
    }

    /// The enabled input sources, plus the chosen one if it has since been turned off, so the
    /// picker still shows it.
    private var inputSourceOptions: [InputSourceSwitcher.Option] {
        var options = InputSourceSwitcher.options()
        if case .fixed(let chosen) = settings.launcherInputSource, !options.contains(where: { $0.id == chosen }) {
            options.append(.init(id: chosen, title: chosen))
        }
        return options
    }

    private func pluginPage(_ plugin: any LauncherPlugin) -> some View {
        Form {
            PageHeader(title: plugin.name, subtitle: plugin.summary) {
                IconTile(icon: plugin.icon, tint: Self.tint(for: plugin.id), size: 64)
            }
            Section {
                Toggle("Enabled", isOn: Binding(
                    get: { isEnabled(plugin) },
                    set: { setEnabled($0, plugin.id) }
                ))
                ForEach(Permissions.needs(of: [plugin]), id: \.permission) { need in
                    PermissionRow(permission: need.permission, uses: need.uses,
                                  granted: permissions.isGranted(need.permission), showsFeature: false)
                }
            }
            if let viewTitle = plugin.viewTitle {
                Section {
                    LabeledContent("Open \(viewTitle)") {
                        HStack {
                            ShortcutRecorder(
                                shortcut: settings.viewShortcut(for: plugin),
                                onRecord: { setViewShortcut($0, plugin.id) },
                                onRecordingChange: actions.setRecording
                            )
                            .fixedSize()
                            Button("Clear") { setViewShortcut(nil, plugin.id) }
                                .disabled(settings.viewShortcut(for: plugin) == nil)
                            Button("Reset") { setViewShortcut(plugin.defaultViewShortcut, plugin.id) }
                                .disabled(settings.viewShortcut(for: plugin) == plugin.defaultViewShortcut)
                        }
                    }
                    if let error = state.viewShortcutErrors[plugin.id] {
                        ErrorText(error)
                    }
                }
            }
            PluginSettingsSections(plugin: plugin, state: pluginState)
        }
        .formStyle(.grouped)
    }

    private var enabledPlugins: [any LauncherPlugin] {
        plugins.filter(isEnabled)
    }

    /// Permissions enabled plugins need that SwiftCast doesn't have.
    private var missingPermissions: [Permission] {
        Permissions.needs(of: enabledPlugins).map(\.permission).filter { !permissions.isGranted($0) }
    }

    private func isEnabled(_ plugin: any LauncherPlugin) -> Bool {
        !settings.disabledPlugins.contains(plugin.id)
    }

    private func setEnabled(_ enabled: Bool, _ id: String) {
        if enabled {
            settings.disabledPlugins.remove(id)
        } else {
            settings.disabledPlugins.insert(id)
        }
    }

    /// A plugin's tile color, the same on every launch for the same id.
    private static func tint(for id: String) -> Color {
        let palette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .green, .teal]
        let hash = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[hash % palette.count]
    }

    private func setShortcut(_ shortcut: Shortcut) {
        state.shortcutError = actions.setShortcut(shortcut)
    }

    private func setViewShortcut(_ shortcut: Shortcut?, _ pluginID: String) {
        state.viewShortcutErrors[pluginID] = actions.setViewShortcut(shortcut, pluginID)
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled { try service.register() } else { try service.unregister() }
            state.loginError = nil
            Log.info("launch at login turned \(enabled ? "on" : "off")", category: "settings")
        } catch {
            state.loginError = error.localizedDescription
            Log.error("can't turn launch at login \(enabled ? "on" : "off") (\(error))", category: "settings")
        }
        state.launchAtLogin = service.status == .enabled
    }

    /// Reveals the log file, or its folder before anything was logged.
    private func showLogs() {
        Log.file.flush()
        let file = Log.file.currentURL
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(Log.file.directory.deletingLastPathComponent())
        }
    }

    /// Choices for how long a closed panel keeps its search.
    private static let restoreChoices: [(label: String, seconds: TimeInterval)] = [
        ("Never", 0), ("15 seconds", 15), ("30 seconds", 30), ("1 minute", 60),
        ("2 minutes", 120), ("5 minutes", 300), ("10 minutes", 600),
    ]

    /// "SwiftCast", or "SwiftCast Dev" for a dev build.
    private static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "SwiftCast"
    }

    private static var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "Development build" }
        return "\(short) (\(info?["CFBundleVersion"] as? String ?? "?"))"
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

    var body: some View {
        LabeledContent {
            if granted {
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                HStack {
                    Label("Not allowed", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Open System Settings…") { Permissions.openSettings(for: permission) }
                }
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
