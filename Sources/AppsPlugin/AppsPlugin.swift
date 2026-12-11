import Foundation
import SwiftCastPluginKit

/// App search: finds installed apps by fuzzy name, ranked by how often and how recently
/// they were opened (usage the app keeps). ↩ opens the app, ⌘↩ shows it in Finder.
///
/// Keeps its extra search folders in the app's preferences (see `AppsSettings`).
@MainActor
public final class AppsPlugin: LauncherPlugin {
    public let id = "apps"
    public let name = "Applications"
    public let summary = "Finds and opens installed apps, ranking the ones you use most first."
    public let icon = ResultIcon.tile("square.grid.2x2.fill", .purple)
    public let sectionTitle = "Applications"
    public let resultLimit = 20
    public let tracksItemStatistics = true

    /// Rescans on panel open only when the last scan is older than this.
    static let rescanInterval: TimeInterval = 60

    let engine: SearchEngine
    let settings: AppsSettings
    private var context: PluginContext?
    private var isIndexing = false
    /// Set when the search folders change mid-scan, so another scan follows.
    private var needsReindex = false
    private var lastIndexed: Date?

    /// Schema of `apps.db`.
    static let schema = """
        DROP TABLE IF EXISTS search_folders;
        CREATE TABLE IF NOT EXISTS launches (
            app_id TEXT PRIMARY KEY, count INTEGER NOT NULL, last_used REAL NOT NULL);
        """

    let database: Database

    public convenience init() {
        self.init(database: .open("apps", schema: Self.schema), preferences: PluginPreferences(pluginID: "apps"))
    }

    init(database: Database, preferences: PluginPreferences) {
        self.database = database
        engine = SearchEngine()
        settings = AppsSettings(preferences: preferences)
        settings.onFoldersChange = { [weak self] in
            self?.lastIndexed = nil
            Task { await self?.reindex() }
        }
    }

    public func activate(_ context: PluginContext) async {
        self.context = context
        engine.usageBoost = context.usageBoost
        handOverLaunches(to: context)
        await reindex()
    }

    /// Gives the app the launches this plugin counted before the app kept usage, once.
    func handOverLaunches(to context: PluginContext) {
        var launches: [UsageRecord] = []
        for row in database.rows("SELECT app_id, count, last_used FROM launches") {
            guard let id = row["app_id"].text, let count = row["count"].int, let lastUsed = row["last_used"].double
            else { continue }
            launches.append(UsageRecord(id: id, count: Int(count), lastUsed: Date(timeIntervalSince1970: lastUsed)))
        }
        guard !launches.isEmpty else { return }
        context.importUsage(launches)
        database.execute("DELETE FROM launches")
    }

    public func results(for query: String) -> [ResultItem] {
        engine.results(for: query, limit: resultLimit).map { result in
            Self.item(for: result, detail: engine.detail(for: result.app))
        }
    }

    public func panelDidShow() {
        Task { await reindex() }
    }

    public func iconPaths() -> [String] {
        engine.apps.map(\.url.path)
    }

    // MARK: - Settings

    public func settingsSections() -> [SettingsSection] {
        [
            SettingsSection("Search Folders", footer: "Apps are found up to three folders deep.", rows: [
                SettingsRow(id: "searchFolders", title: "Search folders", control: .folders(
                    fixed: AppIndexer.defaultRoots,
                    editable: settings.extraFolders,
                    addPrompt: "Choose folders to search for apps")),
            ]),
        ]
    }

    public func setSetting(_ id: String, to value: SettingsValue) {
        guard id == "searchFolders", case .folders(let folders) = value else { return }
        // Skip the default roots and repeats, however the paths are spelled.
        var known = Set(AppIndexer.defaultRoots.map(\.standardizedFileURL))
        settings.extraFolders = folders.filter { known.insert($0.standardizedFileURL).inserted }
    }

    static func item(for result: SearchResult, detail: String?) -> ResultItem {
        let app = result.app
        return ResultItem(
            id: app.id,
            title: app.name,
            highlightedIndices: result.matchedIndices,
            detail: detail,
            subtitle: app.originalName,
            icon: .file(app.url.path),
            actions: [
                ResultAction("Open", .openApplication(app.url)),
                ResultAction("Show in Finder", .revealInFinder(app.url)),
            ],
            match: result.match
        )
    }

    private func reindex() async {
        guard !isIndexing else {
            needsReindex = true
            return
        }
        if let lastIndexed, Date().timeIntervalSince(lastIndexed) < Self.rescanInterval { return }
        isIndexing = true
        needsReindex = false
        let indexer = AppIndexer(roots: AppIndexer.defaultRoots + settings.extraFolders)
        let start = ContinuousClock.now
        let apps = await Task.detached(priority: .utility) { indexer.scan() }.value
        if apps != engine.apps {
            Log.info("indexed \(apps.count) apps from \(indexer.roots.count) folders in \(Log.milliseconds(since: start)) ms",
                     category: "apps")
            engine.update(apps: apps)
            context?.resultsDidChange()
        }
        lastIndexed = Date()
        isIndexing = false
        if needsReindex {
            lastIndexed = nil
            await reindex()
        }
    }
}
