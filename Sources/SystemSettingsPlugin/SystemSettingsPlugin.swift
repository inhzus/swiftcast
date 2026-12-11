import Foundation
import SwiftCastPluginKit

/// System Settings search: finds the panes of System Settings, such as Keyboard or Login
/// Items, and the items inside them, such as Function Keys, by name or keyword. ↩ opens the
/// pane at that item; on an item, ⌘↩ opens its pane.
///
/// The panes are read from macOS once per launch (see `SettingsIndexer`); they only change
/// with a system update.
@MainActor
public final class SystemSettingsPlugin: LauncherPlugin {
    public let id = "systemSettings"
    public let name = "System Settings"
    public let summary = "Finds System Settings panes and the settings inside them, and opens them."
    public let icon = ResultIcon.tile("gearshape.fill", .gray)
    public let sectionTitle = "System Settings"
    public let resultLimit = 8
    public let tracksItemStatistics = true

    let search = SettingsSearch()
    let indexer: SettingsIndexer
    private var context: PluginContext?

    public convenience init() {
        self.init(indexer: SettingsIndexer())
    }

    init(indexer: SettingsIndexer) {
        self.indexer = indexer
    }

    public func activate(_ context: PluginContext) async {
        self.context = context
        search.usageBoost = context.usageBoost
        let indexer = indexer
        let start = ContinuousClock.now
        let entries = await Task.detached(priority: .utility) { indexer.scan() }.value
        Log.info("indexed \(entries.filter(\.isPane).count) settings panes, \(entries.count) entries in \(Log.milliseconds(since: start)) ms",
                 category: "systemSettings")
        search.update(entries: entries)
        context.resultsDidChange()
    }

    public func results(for query: String) -> [ResultItem] {
        search.results(for: query, limit: resultLimit).map(Self.item(for:))
    }

    public func iconPaths() -> [String] {
        Array(Set(search.entries.map(\.iconPath)))
    }

    static func item(for result: SettingsResult) -> ResultItem {
        let entry = result.entry
        var actions = [ResultAction("Open", .open(entry.url))]
        if let paneTitle = entry.paneTitle {
            actions.append(ResultAction("Open \(paneTitle)", .open(entry.paneURL)))
        }
        return ResultItem(
            id: entry.id,
            title: entry.title,
            highlightedIndices: result.matchedIndices,
            subtitle: entry.paneTitle.map { "System Settings › \($0)" } ?? "System Settings",
            icon: .file(entry.iconPath),
            actions: actions,
            match: result.match
        )
    }
}
