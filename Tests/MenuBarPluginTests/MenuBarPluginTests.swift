import Foundation
import SwiftCastPluginKit
import Testing
@testable import MenuBarPlugin

/// A Control Center domain as macOS 27 keeps it: `trackedApplications` is a binary plist of
/// alternating key and value dictionaries.
private func domain(_ apps: [(location: [String: Any], allowed: Bool)]) throws -> [String: Any] {
    var entries: [Any] = []
    for (index, app) in apps.enumerated() {
        entries.append(["index": index])
        entries.append(["location": app.location, "isAllowed": app.allowed, "menuItemLocations": [] as [Any]])
    }
    let data = try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
    return ["trackedApplications": data, "other": "kept"]
}

private func bundle(_ id: String) -> [String: Any] { ["bundle": ["_0": id]] }

struct TrackedApplicationsTests {
    @Test func readsBundleAndPathEntries() throws {
        let records = try TrackedApplications.records(in: domain([
            (bundle("com.example.a"), true),
            (["path": ["_0": "/usr/local/bin/tool"]], false),
            (bundle("com.example.a"), false),  // a duplicate: the first wins
        ]))
        #expect(records == [
            MenuBarRecord(key: "com.example.a", bundleID: "com.example.a", path: nil, isAllowed: true),
            MenuBarRecord(key: "loc:path:/usr/local/bin/tool", bundleID: nil, path: "/usr/local/bin/tool", isAllowed: false),
        ])
    }

    @Test func noListIsNil() throws {
        #expect(try TrackedApplications.records(in: ["something": 1]) == nil)
    }

    @Test func applyingChangesOnlyIsAllowed() throws {
        let original = try domain([(bundle("a"), true), (bundle("b"), true)])
        let (updated, changed) = try TrackedApplications.applying(["a": false, "b": true, "missing": false], to: original)
        #expect(changed == 1)
        #expect(updated["other"] as? String == "kept")
        #expect(try TrackedApplications.records(in: updated)?.map(\.isAllowed) == [false, true])

        var format = PropertyListSerialization.PropertyListFormat.xml
        let entries = try PropertyListSerialization.propertyList(
            from: updated["trackedApplications"] as! Data, options: [], format: &format) as! [Any]
        #expect(format == .binary)
        #expect(entries.count == 4)
        #expect((entries[0] as? [String: Any])?["index"] as? Int == 0)
    }
}

/// A menu bar list kept in memory.
final class FakeStore: MenuBarListStore, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: MenuBarListState
    init(_ state: MenuBarListState) { _state = state }

    var state: MenuBarListState { lock.withLock { _state } }
    func read() -> MenuBarListState { state }

    func setAllowed(_ changes: [String: Bool]) throws {
        lock.withLock {
            guard case .ready(var records) = _state else { return }
            for index in records.indices {
                if let allowed = changes[records[index].key] { records[index].isAllowed = allowed }
            }
            _state = .ready(records)
        }
    }

    var shown: Set<String> {
        guard case .ready(let records) = state else { return [] }
        return Set(records.filter(\.isAllowed).map(\.key))
    }
}

/// A menu bar list whose writes fail.
final class FailingStore: MenuBarListStore, @unchecked Sendable {
    private let base: FakeStore
    init(_ base: FakeStore) { self.base = base }
    func read() -> MenuBarListState { base.read() }
    func setAllowed(_ changes: [String: Bool]) throws { throw MenuBarListError(description: "test") }
}

@MainActor
struct MenuBarPluginTests {
    private static func store(_ shown: [String: Bool]) -> FakeStore {
        FakeStore(.ready(shown.keys.sorted().map {
            MenuBarRecord(key: $0, bundleID: $0, path: nil, isAllowed: shown[$0]!)
        }))
    }

    private static func plugin(_ store: FakeStore) async -> MenuBarPlugin {
        let plugin = MenuBarPlugin(store: store, database: .inMemory(schema: MenuBarPlugin.schema)) { records in
            records.map { MenuBarApp(key: $0.key, name: $0.key, iconPath: nil, isShown: $0.isAllowed, isRunning: false) }
        }
        await plugin.activate(PluginContext())
        return plugin
    }

    @Test func hideThenRestoreKeepsAppsHiddenByHand() async {
        let store = Self.store(["a": true, "b": true, "c": false])
        let plugin = await Self.plugin(store)
        plugin.hideAll()
        await plugin.settle()
        #expect(store.shown.isEmpty)
        #expect(plugin.hiddenByUs == ["a", "b"])

        plugin.restore()
        await plugin.settle()
        #expect(store.shown == ["a", "b"])
        #expect(plugin.hiddenByUs.isEmpty)
    }

    @Test func hidingTwiceStillRestoresEverything() async {
        let store = Self.store(["a": true, "b": false])
        let plugin = await Self.plugin(store)
        plugin.hideAll()
        await plugin.settle()
        plugin.setShown(true, key: "b")  // shown by hand, then hidden again by Hide
        await plugin.settle()
        plugin.hideAll()
        await plugin.settle()
        #expect(plugin.hiddenByUs == ["a", "b"])
        plugin.restore()
        await plugin.settle()
        #expect(store.shown == ["a", "b"])
    }

    @Test func restoreWithoutHideShowsEveryApp() async {
        let store = Self.store(["a": false, "b": false])
        let plugin = await Self.plugin(store)
        plugin.restore()
        await plugin.settle()
        #expect(store.shown == ["a", "b"])
    }

    @Test func showingByHandDropsAnAppFromRestore() async {
        let store = Self.store(["a": true, "b": true])
        let plugin = await Self.plugin(store)
        plugin.hideAll()
        await plugin.settle()
        let row = plugin.viewResults(for: "").first { $0.id == "app:a" }!
        plugin.didPerform(row.actions[0], on: row)
        await plugin.settle()
        #expect(store.shown == ["a"])
        #expect(plugin.hiddenByUs == ["b"])
    }

    @Test func searchOffersOnlyTheView() async {
        let plugin = await Self.plugin(Self.store(["a": true, "b": false]))
        for query in ["menu bar", "hide", "restore", "show all"] {
            let rows = plugin.results(for: query)
            #expect(rows.map(\.id) == ["apps"], "\(query)")
            #expect(rows.first?.actions.first?.effect == .openView)
        }
        #expect(plugin.results(for: "menu bar").first?.detail == "2 apps · 1 shown")
        #expect(plugin.results(for: "calendar").isEmpty)
    }

    @Test func viewFindsHideAndRestoreByName() async {
        let plugin = await Self.plugin(Self.store(["a": true, "b": false]))
        #expect(plugin.viewResults(for: "hide").first?.id == "hideAll")
        #expect(plugin.viewResults(for: "restore").first?.id == "restore")
        #expect(plugin.viewResults(for: "show all").map(\.id) == ["restore"])
    }

    @Test func viewListsHideRestoreThenApps() async {
        let plugin = await Self.plugin(Self.store(["a": true, "b": false]))
        let rows = plugin.viewResults(for: "")
        #expect(rows.map(\.id) == ["hideAll", "restore", "app:a", "app:b"])
        #expect(rows.map(\.detail) == [nil, nil, "Shown", "Hidden"])
        #expect(rows[2].actions == [ResultAction("Hide", .custom("app:a"), keepsPanelOpen: true)])
        #expect(rows[3].actions.first?.title == "Show")
        #expect(rows.allSatisfy { $0.actions.first?.keepsPanelOpen == true })
    }

    @Test func viewFiltersByName() async {
        let plugin = await Self.plugin(Self.store(["Dropbox": true, "Docker": true]))
        let rows = plugin.viewResults(for: "drop")
        #expect(rows.map(\.id) == ["app:Dropbox"])
        #expect(rows.first?.highlightedIndices == [0, 1, 2, 3])
    }

    @Test func togglingFromTheViewFlipsTheRow() async {
        let store = Self.store(["a": true])
        let plugin = await Self.plugin(store)
        let row = plugin.viewResults(for: "a")[0]
        plugin.didPerform(row.actions[0], on: row)
        #expect(plugin.viewResults(for: "a")[0].detail == "Hidden")  // at once, before the write
        await plugin.settle()
        #expect(store.shown.isEmpty)
        #expect(plugin.viewResults(for: "a")[0].actions[0].title == "Show")
    }

    @Test func withoutAccessOffersToGrantIt() async {
        let plugin = await Self.plugin(FakeStore(.needsAccess))
        #expect(plugin.permissions.map(\.permission) == [.fullDiskAccess])
        #expect(plugin.viewResults(for: "").map(\.actions.first?.effect) == [.open(MenuBarPlugin.fullDiskAccessURL)])
        #expect(plugin.results(for: "menu bar").first?.actions.first?.effect == .open(MenuBarPlugin.fullDiskAccessURL))
    }

    @Test func tellsTheAppOnlyWhenTheListChanged() async {
        let store = Self.store(["a": true, "b": false])
        let plugin = MenuBarPlugin(store: store, database: .inMemory(schema: MenuBarPlugin.schema)) { records in
            records.map { MenuBarApp(key: $0.key, name: $0.key, iconPath: nil, isShown: $0.isAllowed, isRunning: false) }
        }
        var notified = 0
        await plugin.activate(PluginContext(resultsDidChange: { notified += 1 }))
        #expect(notified == 1)

        await plugin.refresh()  // as when the panel opens, with nothing changed
        #expect(notified == 1)

        try? store.setAllowed(["b": true])  // changed outside SwiftCast
        await plugin.refresh()
        #expect(notified == 2)
        #expect(plugin.results(for: "menu bar").first?.detail == "2 apps · 2 shown")
    }

    @Test func aFailedWriteStillShowsTheListAsItIs() async {
        let store = FailingStore(Self.store(["a": true]))
        let plugin = MenuBarPlugin(store: store, database: .inMemory(schema: MenuBarPlugin.schema)) { records in
            records.map { MenuBarApp(key: $0.key, name: $0.key, iconPath: nil, isShown: $0.isAllowed, isRunning: false) }
        }
        var notified = 0
        await plugin.activate(PluginContext(resultsDidChange: { notified += 1 }))
        plugin.setShown(false, key: "a")
        #expect(notified == 2)  // at once, before the write
        #expect(plugin.viewResults(for: "a")[0].detail == "Hidden")
        await plugin.settle()
        #expect(notified == 3)  // the read after the failed write puts it back
        #expect(plugin.viewResults(for: "a")[0].detail == "Shown")
    }

    @Test func unsupportedOffersNothing() async {
        let plugin = await Self.plugin(FakeStore(.unsupported))
        #expect(plugin.permissions.isEmpty)
        #expect(plugin.viewResults(for: "").isEmpty)
        #expect(plugin.results(for: "hide").isEmpty)
    }
}
