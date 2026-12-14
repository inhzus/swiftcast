import Foundation
import SwiftCastPluginKit
import Testing
@testable import SwiftCastCore

/// A ⌃⌫ awaiting its second press must not survive a refresh or a restored panel, even
/// when the query and the selected row stay the same.
@MainActor
struct PendingDeletionResetTests {
    let plugin = FakePlugin(id: "first")
    let database = Database.inMemory(schema: AppDatabase.schema)
    let effects = RecordingEffects()
    let model: LauncherViewModel

    init() {
        let usage = UsageStore(database: database)
        let host = PluginHost(plugins: [plugin], usage: usage)
        model = LauncherViewModel(host: host, history: QueryHistory(database: database), usage: usage,
                                  stats: UsageStats(database: database), effects: effects)
        let delete = ResultAction("Delete", .custom("delete"), isDestructive: true)
        plugin.results = [row("a", actions: [ResultAction("Copy", .copy("a")), delete])]
        model.userEdited("a")
    }

    @Test func restoreCancelsThePendingDeletion() {
        var noticeChanges = 0
        model.onNoticeChange = { noticeChanges += 1 }
        #expect(model.performDestructive())
        #expect(model.pendingDeletion != nil)

        model.restore()
        #expect(model.pendingDeletion == nil)
        #expect(noticeChanges == 2)  // the stale hint is redrawn

        #expect(model.performDestructive())  // asks again rather than deleting
        #expect(effects.performed.isEmpty)
        #expect(model.pendingDeletion?.result.id == "a")
    }

    @Test func refreshCancelsThePendingDeletion() {
        #expect(model.performDestructive())
        model.refresh()
        #expect(model.pendingDeletion == nil)
        #expect(model.selectedItem?.result.id == "a")

        #expect(model.performDestructive())
        #expect(effects.performed.isEmpty)
    }
}
