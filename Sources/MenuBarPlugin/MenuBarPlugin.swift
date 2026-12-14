import AppKit
import SQLiteData
import SwiftCastPluginKit

/// Menu Bar Apps: a view in the launcher (type "menu bar") that shows or hides any app's icons
/// in the menu bar, one by one, or all at once ("Hide Menu Bar Apps"), and brings back the ones
/// it hid ("Restore Menu Bar Apps"). Search offers only the row that opens the view.
///
/// It flips the same switches as System Settings → Menu Bar → Allow in the Menu Bar, which
/// macOS 27 keeps in Control Center's preferences (see `ControlCenterMenuBarList`, learned from
/// ClearBar). Reading them needs Full Disk Access; on older macOS the plugin offers nothing.
@MainActor
public final class MenuBarPlugin: LauncherPlugin {
    public let id = "menuBar"
    public let name = "Menu Bar Apps"
    public let summary = "Type “menu bar” to list apps, then show or hide their menu bar icons one by one or all at once."
    public let icon = ResultIcon.tile("menubar.rectangle", .teal)
    public let sectionTitle = "Menu Bar"
    public let resultLimit = 1
    public let viewTitle: String? = "Menu Bar Apps"

    static let listID = "apps"
    static let hideID = "hideAll"
    static let restoreID = "restore"
    static let appPrefix = "app:"
    static let fullDiskAccessURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// What the last read found.
    private(set) var state: MenuBarListState?
    /// The apps in the list, running first, then by name; SwiftCast isn't among them.
    private(set) var apps: [MenuBarApp] = []

    private let store: any MenuBarListStore
    private let database: SwiftCastPluginKit.Database
    private let resolve: @MainActor ([MenuBarRecord]) -> [MenuBarApp]
    private var context: PluginContext?
    /// Reads and writes run one after another, in order, off the main actor.
    private var queue: Task<Void, Never>?
    private var isRefreshing = false

    public convenience init() {
        self.init(store: ControlCenterMenuBarList(), database: .open("menuBar", schema: Self.schema),
                  resolve: MenuBarApp.resolve)
    }

    init(store: any MenuBarListStore, database: SwiftCastPluginKit.Database,
         resolve: @escaping @MainActor ([MenuBarRecord]) -> [MenuBarApp]) {
        self.store = store
        self.database = database
        self.resolve = resolve
    }

    static let schema = "CREATE TABLE IF NOT EXISTS hidden (key TEXT PRIMARY KEY);"

    // MARK: - Lifecycle

    public func activate(_ context: PluginContext) async {
        self.context = context
        await refresh()
    }

    public func deactivate() {
        context = nil
    }

    public func panelDidShow() {
        scheduleRefresh()
    }

    public var permissions: [PermissionNeed] {
        state == .unsupported ? [] : [PermissionNeed(.fullDiskAccess, reason: "To show and hide apps’ icons in the menu bar")]
    }

    // MARK: - Launcher

    /// The view's row in search, also found by what its Hide and Restore rows do.
    private static let listCandidates = ["Menu Bar Apps", "Menubar apps", "Menu bar icons", "Hide Menu Bar Apps",
                                         "Hide all apps in the menu bar", "Clear menu bar", "Restore Menu Bar Apps",
                                         "Show all apps in the menu bar", "Show menubar icons"]
        .map(FuzzyMatcher.Candidate.init)
    private static let hideCandidates = ["Hide Menu Bar Apps", "Hide all apps in the menu bar", "Clear menu bar",
                                         "Hide menubar icons"].map(FuzzyMatcher.Candidate.init)
    private static let restoreCandidates = ["Restore Menu Bar Apps", "Show all apps in the menu bar",
                                            "Show menubar icons", "Unhide menu bar apps"].map(FuzzyMatcher.Candidate.init)

    public func results(for query: String) -> [ResultItem] {
        guard let q = FuzzyMatcher.Query(query), let state, state != .unsupported else { return [] }
        guard let (match, indices) = Self.match(q, Self.listCandidates) else { return [] }
        var row = ResultItem(
            id: Self.listID, title: name, highlightedIndices: indices,
            detail: apps.isEmpty ? nil : "\(Self.apps(apps.count)) · \(apps.count { $0.isShown }) shown",
            icon: icon, actions: [ResultAction("Open", .openView)], match: match)
        if state == .needsAccess {
            row.subtitle = "Needs Full Disk Access · ↩ opens System Settings"
            row.actions = [ResultAction("Open System Settings", .open(Self.fullDiskAccessURL))]
        }
        return [row]
    }

    /// The best match of `q` with the first candidate (the title, highlighted), or a word
    /// start of the others (aliases).
    private static func match(_ q: FuzzyMatcher.Query, _ candidates: [FuzzyMatcher.Candidate]) -> (MatchQuality, [Int])? {
        if let title = FuzzyMatcher.match(q, candidates[0]) {
            return (title.tier.quality, title.indices)
        }
        let aliases = candidates.dropFirst().compactMap { FuzzyMatcher.match(q, $0) }
            .filter { $0.tier.rawValue >= FuzzyMatcher.Tier.wordPrefix.rawValue }
        return aliases.map(\.tier.quality).max().map { ($0, []) }
    }

    private func hideRow(indices: [Int]) -> ResultItem {
        let count = apps.count { $0.isShown }
        return ResultItem(
            id: Self.hideID, title: "Hide Menu Bar Apps", highlightedIndices: indices,
            subtitle: count == 0 ? "Every app’s icon is hidden" : "Hides \(Self.apps(count))’ icons; Restore brings them back",
            icon: .tile("eye.slash", .pink),
            actions: [ResultAction("Hide", .custom(Self.hideID), keepsPanelOpen: true)])
    }

    private func restoreRow(indices: [Int]) -> ResultItem {
        let saved = hiddenByUs
        let count = restoreTargets.count
        let subtitle = count == 0 ? "Every app’s icon is shown"
            : saved.isEmpty ? "Shows every app’s icon (\(Self.apps(count)))"
            : "Shows the \(Self.apps(count)) Hide Menu Bar Apps hid"
        return ResultItem(
            id: Self.restoreID, title: "Restore Menu Bar Apps", highlightedIndices: indices, subtitle: subtitle,
            icon: .tile("eye.fill", .green),
            actions: [ResultAction("Restore", .custom(Self.restoreID), keepsPanelOpen: true)])
    }

    private static func apps(_ count: Int) -> String {
        count == 1 ? "1 app" : "\(count) apps"
    }

    public func didPerform(_ action: ResultAction, on item: ResultItem) {
        guard case .custom(let id) = action.effect else { return }
        switch id {
        case Self.hideID: hideAll()
        case Self.restoreID: restore()
        default:
            guard id.hasPrefix(Self.appPrefix) else { return }
            let key = String(id.dropFirst(Self.appPrefix.count))
            guard let app = apps.first(where: { $0.key == key }) else { return }
            setShown(!app.isShown, key: key)
        }
    }

    public func iconPaths() -> [String] {
        apps.compactMap(\.iconPath)
    }

    // MARK: - View

    /// Every app in the list, with Hide and Restore first when nothing's typed. ↩ shows or
    /// hides the app and leaves the panel open, so several can be changed in a row.
    public func viewResults(for query: String) -> [ResultItem] {
        switch state {
        case nil, .unsupported:
            return []
        case .needsAccess:
            return [ResultItem(
                id: "grantAccess", title: "Grant Full Disk Access…",
                subtitle: "SwiftCast needs it to read and change which apps show in the menu bar",
                icon: .tile("lock.shield.fill", .red),
                actions: [ResultAction("Open System Settings", .open(Self.fullDiskAccessURL))])]
        case .ready:
            break
        }
        // Hide and Restore, when they'd do something: first with nothing typed; otherwise
        // ranked with the apps by how well they match, so an app's name still finds the app.
        let canHide = apps.contains(where: \.isShown), canRestore = !restoreTargets.isEmpty
        guard let q = FuzzyMatcher.Query(query) else {
            return (canHide ? [hideRow(indices: [])] : []) + (canRestore ? [restoreRow(indices: [])] : [])
                + apps.map { appRow($0, indices: []) }
        }
        var ranked: [(row: ResultItem, match: MatchQuality, score: Int)] = []
        if canHide, let (match, indices) = Self.match(q, Self.hideCandidates) {
            ranked.append((hideRow(indices: indices), match, .max))
        }
        if canRestore, let (match, indices) = Self.match(q, Self.restoreCandidates) {
            ranked.append((restoreRow(indices: indices), match, .max))
        }
        for app in apps {
            guard let match = FuzzyMatcher.match(q, FuzzyMatcher.Candidate(app.name)) else { continue }
            ranked.append((appRow(app, indices: match.indices), match.tier.quality, match.score))
        }
        return ranked.sorted { ($0.match, $0.score) > ($1.match, $1.score) }.map(\.row)
    }

    private func appRow(_ app: MenuBarApp, indices: [Int]) -> ResultItem {
        ResultItem(
            id: Self.appPrefix + app.key, title: app.name, highlightedIndices: indices,
            detail: app.isShown ? "Shown" : "Hidden",
            subtitle: app.isRunning ? "Running" : nil,
            icon: app.iconPath.map(ResultIcon.file) ?? .tile("app.dashed", .gray),
            actions: [ResultAction(app.isShown ? "Hide" : "Show", .custom(Self.appPrefix + app.key),
                                   keepsPanelOpen: true)])
    }

    // MARK: - Settings

    public func settingsSections() -> [SettingsSection] {
        let status = switch state {
        case nil: "Reading…"
        case .unsupported: "Needs macOS 27 or later"
        case .needsAccess: "Needs Full Disk Access"
        case .ready: "\(Self.apps(apps.count)) · \(apps.count { $0.isShown }) shown"
        }
        return [SettingsSection(
            footer: "Type “menu bar” in SwiftCast to choose which apps show their icons. These are the same switches as System Settings → Menu Bar → Allow in the Menu Bar.",
            rows: [SettingsRow(id: "status", title: "Menu bar apps", control: .value(status))])]
    }

    // MARK: - Changing the list

    /// The keys Hide Menu Bar Apps hid and Restore will show again.
    var hiddenByUs: Set<String> {
        database.read { db in
            try Set(#sql("SELECT key FROM hidden", as: String.self).fetchAll(db))
        } ?? []
    }

    /// The apps Restore shows: the ones Hide hid, or, when it hid none, every hidden one.
    private var restoreTargets: [String] {
        let saved = hiddenByUs
        return apps.filter { !$0.isShown && (saved.isEmpty || saved.contains($0.key)) }.map(\.key)
    }

    func hideAll() {
        let keys = apps.filter(\.isShown).map(\.key)
        guard !keys.isEmpty else { return }
        // Added to what an earlier Hide saved, so hiding twice still restores everything.
        database.write { db in
            for key in keys {
                try #sql("INSERT OR IGNORE INTO hidden (key) VALUES (\(bind: key))").execute(db)
            }
        }
        Log.info("hiding \(keys.count) menu bar apps", category: "menuBar")
        write(Dictionary(uniqueKeysWithValues: keys.map { ($0, false) }))
    }

    func restore() {
        let keys = restoreTargets
        database.write { try #sql("DELETE FROM hidden").execute($0) }
        guard !keys.isEmpty else { return }
        Log.info("restoring \(keys.count) menu bar apps", category: "menuBar")
        write(Dictionary(uniqueKeysWithValues: keys.map { ($0, true) }))
    }

    func setShown(_ shown: Bool, key: String) {
        // Shown by hand, it's no longer Hide's to restore.
        if shown {
            database.write { try #sql("DELETE FROM hidden WHERE key = \(bind: key)").execute($0) }
        }
        write([key: shown])
    }

    /// Shows the change at once, then writes it and reads the list back.
    private func write(_ changes: [String: Bool]) {
        for index in apps.indices {
            if let shown = changes[apps[index].key] { apps[index].isShown = shown }
        }
        notify()
        let store = store
        enqueue {
            do {
                try await Task.detached(priority: .userInitiated) { try store.setAllowed(changes) }.value
            } catch {
                Log.error("can't change the menu bar list (\(error))", category: "menuBar")
            }
        }
        scheduleRefresh(force: true)
    }

    // MARK: - Reading the list

    /// Reads the list again, after any pending writes; skipped while a read is already queued.
    private func scheduleRefresh(force: Bool = false) {
        guard force || !isRefreshing else { return }
        isRefreshing = true
        enqueue { [weak self] in await self?.refresh() }
    }

    /// Reads the list and updates `apps`, then tells the app if anything changed: it's read
    /// each time the panel opens, and telling the app makes it search again.
    func refresh() async {
        let store = store
        let newState = await Task.detached(priority: .userInitiated) { store.read() }.value
        isRefreshing = false
        let newApps: [MenuBarApp]
        if case .ready(let records) = newState {
            let own = Bundle.main.bundleIdentifier
            newApps = resolve(records.filter { $0.bundleID == nil || $0.bundleID != own })
        } else {
            newApps = []
        }
        let changed = newState != state || newApps != apps
        state = newState
        apps = newApps
        if changed { notify() }
    }

    /// Waits for the work queued before, so writes and reads happen in order.
    func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = queue
        queue = Task {
            await previous?.value
            await work()
        }
    }

    /// Waits until queued reads and writes are done. For tests.
    func settle() async {
        while let task = queue {
            await task.value
            if queue == task { return }
        }
    }

    private func notify() {
        context?.resultsDidChange()
    }
}

/// An app in the menu bar's list, as shown in the menu.
struct MenuBarApp: Equatable, Sendable {
    var key: String
    var name: String
    /// The app bundle, for its icon.
    var iconPath: String?
    var isShown: Bool
    var isRunning: Bool

    /// Names the records' apps from what's running or installed, as ClearBar does: running
    /// apps first, then by name.
    @MainActor
    static func resolve(_ records: [MenuBarRecord]) -> [MenuBarApp] {
        let running = NSWorkspace.shared.runningApplications
        let runningByID = Dictionary(running.compactMap { app in app.bundleIdentifier.map { ($0, app) } },
                                     uniquingKeysWith: { first, _ in first })
        return records.map { record in
            let app = record.bundleID.flatMap { runningByID[$0] } ?? record.path.flatMap { path in
                running.first { $0.bundleURL?.path == path || $0.executableURL?.path == path }
            }
            let url = app?.bundleURL
                ?? record.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                ?? record.path.map { URL(filePath: $0) }
            let name = app?.localizedName.flatMap { $0.isEmpty ? nil : $0 }
                ?? url.flatMap { FileManager.default.fileExists(atPath: $0.path)
                    ? FileManager.default.displayName(atPath: $0.path).replacing(/\.app$/, with: "") : nil }
                ?? record.key.split(separator: ".").last.map(String.init) ?? record.key
            return MenuBarApp(key: record.key, name: name,
                              iconPath: url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0.path : nil },
                              isShown: record.isAllowed, isRunning: app != nil)
        }
        .sorted { ($0.isRunning ? 0 : 1, $0.name.lowercased()) < ($1.isRunning ? 0 : 1, $1.name.lowercased()) }
    }
}
