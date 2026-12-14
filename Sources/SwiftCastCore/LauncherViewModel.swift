import Foundation
import SwiftCastPluginKit

/// A row in the launcher, with the plugin it came from.
public struct LauncherItem: Hashable, Sendable {
    public let pluginID: String
    public let result: ResultItem

    public init(pluginID: String, result: ResultItem) {
        self.pluginID = pluginID
        self.result = result
    }
}

/// Carries out the effects plugins ask for (see `Effect`); the app supplies it.
@MainActor
public protocol EffectPerforming {
    func perform(_ effect: Effect)
}

@MainActor
public final class LauncherViewModel {
    /// The plugins; only enabled ones are asked for results.
    public let host: PluginHost
    /// Most rows shown: every plugin's limit added up, so turning plugins on never needs
    /// more rows.
    public let itemLimit: Int

    public var query = "" {
        didSet {
            pendingDeletion = nil
            notice = nil
            measure("search") { items = makeItems() }
            selection = 0
            measure("view") { onResultsChange() }
        }
    }
    public var selection = 0 {
        didSet {
            guard selection != oldValue else { return }
            pendingDeletion = nil
            notice = nil
            onSelectionChange()
        }
    }
    public private(set) var items: [LauncherItem] = []
    /// The plugin whose own view is showing (see `Effect.openView`), if any. Searches go
    /// only to it while it's open.
    public private(set) var openView: (any LauncherPlugin)?
    /// The subview of `openView` that's showing (see `Effect.openSubview`), or `nil` for the
    /// plugin's own view.
    public private(set) var openViewID: String?
    /// Whether Esc in the open subview goes back to its plugin's own view rather than to the
    /// search: it was opened from there.
    private var subviewReturnsToView = false

    /// How the open view draws, or `nil` in the search.
    public var openLayout: ViewLayout? {
        guard let openView else { return nil }
        guard let openViewID else { return openView.viewLayout }
        return openView.viewLayout(for: openViewID)
    }

    /// Heading of the open view, or `nil` in the search.
    public var openTitle: String? {
        guard let openView else { return nil }
        let title = if let openViewID { openView.viewTitle(for: openViewID) } else { openView.viewTitle }
        return title ?? openView.name
    }

    /// The fields of the open form subview, or `nil` when no form is showing.
    public var formFields: [FormField]? {
        if case .form(let fields)? = openLayout { fields } else { nil }
    }

    /// The row the user pressed ⌃⌫ on once; a second ⌃⌫ runs its destructive action. Cleared
    /// when the selection, the query or the view changes.
    public private(set) var pendingDeletion: LauncherItem?
    /// A short message for the user, such as "Snippet saved" after a form, shown until the
    /// selection or the query changes.
    public private(set) var notice: String?

    /// The shortcuts that open plugins' views, as shown, by plugin ID.
    public var viewShortcuts: [String: String] = [:]

    public var onResultsChange: () -> Void = {}
    public var onSelectionChange: () -> Void = {}
    public var onDismiss: () -> Void = {}
    /// `pendingDeletion` or `notice` changed without the rows or selection changing.
    public var onNoticeChange: () -> Void = {}
    /// Times a named phase of a search, for the app's latency log.
    public var measure: (String, () -> Void) -> Void = { $1() }

    private let history: QueryHistory
    private let usage: UsageStore
    private let stats: UsageStats
    private let effects: any EffectPerforming
    private var historyCursor = HistoryCursor()

    public init(host: PluginHost, history: QueryHistory, usage: UsageStore, stats: UsageStats,
                effects: any EffectPerforming) {
        self.host = host
        self.history = history
        self.usage = usage
        self.stats = stats
        self.effects = effects
        itemLimit = host.plugins.map(\.resultLimit).reduce(0, +)
    }

    /// The user typed: any history browsing ends, so ↑/↓ move through results again.
    public func userEdited(_ text: String) {
        historyCursor.reset()
        query = text
    }

    /// Clears the search, closes any plugin view and stops browsing history.
    public func reset() {
        historyCursor.reset()
        openView = nil
        openViewID = nil
        subviewReturnsToView = false
        query = ""
    }

    /// Shows `plugin`'s own view, with an empty search.
    public func open(_ plugin: any LauncherPlugin) {
        historyCursor.reset()
        openView = plugin
        openViewID = nil
        subviewReturnsToView = false
        query = ""
    }

    /// Shows `plugin`'s subview `viewID`, with an empty search. Esc goes back to where it
    /// was opened from: the plugin's own view, or the search.
    public func open(_ plugin: any LauncherPlugin, subview viewID: String) {
        historyCursor.reset()
        subviewReturnsToView = openView === plugin && openViewID == nil
        openView = plugin
        openViewID = viewID
        query = ""
    }

    /// Esc: goes back from a subview to where it was opened from, or from a plugin's view to
    /// the search, empty.
    public func closeView() {
        guard openView != nil else { return }
        if openViewID != nil && subviewReturnsToView {
            openViewID = nil
            subviewReturnsToView = false
            historyCursor.reset()
            query = ""
        } else {
            closeAllViews()
        }
    }

    /// Goes back to the search, empty, from any view or subview.
    public func closeAllViews() {
        guard openView != nil else { return }
        openView = nil
        openViewID = nil
        subviewReturnsToView = false
        historyCursor.reset()
        query = ""
    }

    /// Re-runs the current search for a restored panel, keeping the selected row.
    public func restore() {
        historyCursor.reset()
        refresh()
    }

    /// ↑: in an empty field, or while browsing, steps to an older search and returns its text
    /// for the field; otherwise moves the selection up and returns `nil`.
    public func moveUp() -> String? {
        if let text = stepHistory(1) { return text }
        moveSelection(by: -1)
        return nil
    }

    /// ↓: while browsing, steps to a newer search (or back to an empty field) and returns its
    /// text; otherwise moves the selection down and returns `nil`.
    public func moveDown() -> String? {
        if let text = stepHistory(-1) { return text }
        moveSelection(by: 1)
        return nil
    }

    private func stepHistory(_ delta: Int) -> String? {
        guard openView == nil, query.isEmpty || historyCursor.isBrowsing,
              let text = historyCursor.move(delta, through: history.entries) else { return nil }
        query = text
        return text
    }

    public var selectedItem: LauncherItem? {
        items.indices.contains(selection) ? items[selection] : nil
    }

    /// Recomputes results for the same query after the index changes, keeping the selected
    /// row selected when it's still in the list. Any ⌃⌫ awaiting its second press is
    /// cancelled, so a refresh or a reopened panel never deletes on a single press.
    public func refresh() {
        let selected = selectedItem
        let hadPendingDeletion = pendingDeletion != nil
        pendingDeletion = nil
        items = makeItems()
        let oldSelection = selection
        selection = items.firstIndex {
            $0.pluginID == selected?.pluginID && $0.result.id == selected?.result.id
        } ?? 0
        onResultsChange()
        // An unchanged selection doesn't redraw the hints; clear the stale confirmation.
        if hadPendingDeletion && selection == oldSelection { onNoticeChange() }
    }

    public func moveSelection(by delta: Int) {
        guard !items.isEmpty else { return }
        selection = min(max(selection + delta, 0), items.count - 1)
    }

    /// The global shortcut that does what ↩ does on `item`, as shown: its plugin's view
    /// shortcut, on the row that opens the view.
    public func shortcut(for item: LauncherItem) -> String? {
        guard openView == nil, item.result.actions.first?.effect == .openView else { return nil }
        return viewShortcuts[item.pluginID]
    }

    /// The plugin that `item` came from.
    public func plugin(for item: LauncherItem) -> (any LauncherPlugin)? {
        host.plugin(id: item.pluginID)
    }

    /// ↩: runs the selected row's first action.
    public func performPrimary() {
        perform(actionAt: 0)
    }

    /// ⌘↩: runs the selected row's second action, if it has one.
    public func performSecondary() {
        perform(actionAt: 1)
    }

    /// ⌃⌫: the first press on a row with a destructive action asks for a second (see
    /// `pendingDeletion`); the second runs it, keeps the panel open and refreshes the rows,
    /// keeping the selection at the same place, and shows the plugin's message as the
    /// `notice` when it failed. Returns whether the selected row has one.
    @discardableResult
    public func performDestructive() -> Bool {
        guard let item = selectedItem,
              let action = item.result.actions.first(where: \.isDestructive) else { return false }
        guard pendingDeletion == item else {
            pendingDeletion = item
            notice = nil
            onNoticeChange()
            return true
        }
        pendingDeletion = nil
        effects.perform(action.effect)
        let failure = plugin(for: item)?.didPerformDestructive(action, on: item.result)
        let index = selection
        items = makeItems()
        selection = items.isEmpty ? 0 : min(index, items.count - 1)
        // Set after the selection, whose change clears the notice.
        notice = failure
        onResultsChange()
        if failure != nil { onNoticeChange() }
        return true
    }

    /// ⌘↩ in a form: checks the required fields are filled in, then hands `values` to the
    /// plugin. When it's saved, goes to the plugin's own view (or the search, when it has
    /// none) with the plugin's message. `nil` when no form is showing.
    @discardableResult
    public func submitForm(_ values: [String: String]) -> FormOutcome? {
        guard let plugin = openView, let viewID = openViewID, let fields = formFields else { return nil }
        if let missing = fields.first(where: {
            $0.isRequired && (values[$0.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return .invalid(fieldID: missing.id, message: "\(missing.label) is required")
        }
        let outcome = plugin.submitForm(viewID: viewID, values: values)
        if case .done(let message) = outcome {
            if plugin.viewTitle != nil { open(plugin) } else { closeAllViews() }
            notice = message
            onNoticeChange()
        }
        return outcome
    }

    private func perform(actionAt index: Int) {
        guard let item = selectedItem, item.result.actions.indices.contains(index) else { return }
        let action = item.result.actions[index]
        // Destructive actions run only on ⌃⌫, after a second press.
        guard !action.isDestructive else { return }
        // Taken before anything changes the query or the open view.
        let inSearch = openView == nil
        let query = query
        if action.effect == .openView, let plugin = plugin(for: item) {
            open(plugin)
        } else if case .openSubview(let viewID) = action.effect, let plugin = plugin(for: item) {
            open(plugin, subview: viewID)
        } else if action.keepsPanelOpen {
            effects.perform(action.effect)
            if let plugin = self.plugin(for: item) {
                plugin.didPerform(action, on: item.result)
                stats.record(item.result, from: plugin)
            }
            // The plugin's rows show what changed; the selection stays on the same row.
            refresh()
        } else {
            // Hide first so the panel disappears without waiting on the effect or on saving.
            onDismiss()
            effects.perform(action.effect)
            if let plugin = self.plugin(for: item) {
                plugin.didPerform(action, on: item.result)
                stats.record(item.result, from: plugin)
            }
        }
        guard inSearch else { return }
        usage.increment(UsageStore.Key(pluginID: item.pluginID, itemID: item.result.id))
        history.record(query)
    }

    private func makeItems() -> [LauncherItem] {
        if let openView {
            let rows: [ResultItem]
            if let viewID = openViewID {
                // A form has fields instead of rows.
                if case .form = openView.viewLayout(for: viewID) { return [] }
                rows = openView.viewResults(for: query, in: viewID)
            } else {
                rows = openView.viewResults(for: query)
            }
            return rows.map { LauncherItem(pluginID: openView.id, result: $0) }
        }
        let items = host.enabledPlugins.flatMap { plugin in
            plugin.results(for: query).prefix(plugin.resultLimit).map {
                LauncherItem(pluginID: plugin.id, result: $0)
            }
        }
        // With no query there's nothing to rank.
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return items }
        let now = Date()
        return ResultRanker.rank(items, match: \.result.match) {
            usage.boost(for: UsageStore.Key(pluginID: $0.pluginID, itemID: $0.result.id), at: now)
        }
    }
}
