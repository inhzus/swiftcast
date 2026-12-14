import Foundation
import SwiftCastPluginKit
import Testing
@testable import SwiftCastCore

@MainActor
struct LauncherViewModelTests {
    let first = FakePlugin(id: "first", resultLimit: 2)
    let second = FakePlugin(id: "second", viewTitle: "Second View")
    let database = Database.inMemory(schema: AppDatabase.schema)
    let effects = RecordingEffects()
    let history: QueryHistory
    let usage: UsageStore
    let stats: UsageStats
    let host: PluginHost
    let model: LauncherViewModel

    init() {
        history = QueryHistory(database: database)
        usage = UsageStore(database: database)
        host = PluginHost(plugins: [first, second], usage: usage)
        stats = UsageStats(database: database)
        model = LauncherViewModel(host: host, history: history, usage: usage, stats: stats, effects: effects)
    }

    private var shownIDs: [String] { model.items.map(\.result.id) }

    @Test func capsEachPluginAndSkipsDisabledOnes() {
        first.results = [row("a"), row("b"), row("c")]
        second.results = [row("x")]
        model.query = "q"
        #expect(shownIDs == ["a", "b", "x"])

        host.setDisabled(["first"])
        model.refresh()
        #expect(shownIDs == ["x"])
    }

    @Test func ranksByMatchOnlyWithAQuery() {
        first.resultsByQuery = ["": [row("weak", match: .fuzzy)], "q": [row("weak", match: .fuzzy)]]
        second.resultsByQuery = ["": [row("strong", match: .exact)], "q": [row("strong", match: .exact)]]
        model.query = "q"
        #expect(shownIDs == ["strong", "weak"])
        model.query = ""
        #expect(shownIDs == ["weak", "strong"])
    }

    @Test func refreshKeepsTheSelectedRow() {
        first.results = [row("a"), row("b")]
        model.query = "q"
        model.moveSelection(by: 1)
        #expect(model.selectedItem?.result.id == "b")
        first.results = [row("b"), row("a")]
        model.refresh()
        #expect(model.selectedItem?.result.id == "b")
        #expect(model.selection == 0)
    }

    @Test func historyStepsOnlyFromAnEmptyFieldOrWhileBrowsing() {
        history.record("older")
        history.record("newer")
        first.results = [row("a"), row("b")]

        model.userEdited("typed")
        #expect(model.moveUp() == nil)  // moves the selection instead

        model.userEdited("")
        #expect(model.moveUp() == "newer")
        #expect(model.moveUp() == "older")
        #expect(model.moveDown() == "newer")
        #expect(model.moveDown() == "")
        #expect(model.moveDown() == nil)
    }

    @Test func clearingTheFieldWhileBrowsingStartsAgainFromTheNewest() {
        history.record("a")
        history.record("b")
        #expect(model.moveUp() == "b")
        #expect(model.moveUp() == "a")
        model.userEdited("")  // the clear button
        #expect(model.moveUp() == "b")
    }

    @Test func performHidesThenRunsTheEffectThenTellsThePlugin() {
        var events: [String] = []
        model.onDismiss = { events.append("dismiss") }
        effects.onPerform = { events.append("effect \($0)") }
        first.results = [row("a")]
        model.userEdited("a")

        model.performSecondary()
        #expect(events == ["dismiss", "effect \(Effect.copy("aa"))"])
        #expect(first.log == ["didPerform Copy Twice a"])
        #expect(usage.count(for: UsageStore.Key(pluginID: "first", itemID: "a")) == 1)
        #expect(history.entries == ["a"])
    }

    @Test func customEffectClosesThePanelAndLeavesTheActionToThePlugin() {
        var dismissed = false
        model.onDismiss = { dismissed = true }
        first.results = [row("a", actions: [ResultAction("Hide", .custom("hide"))])]
        model.userEdited("a")

        model.performPrimary()
        #expect(dismissed)
        #expect(effects.performed == [.custom("hide")])
        #expect(first.log == ["didPerform Hide a"])
    }

    @Test func actionsThatKeepThePanelOpenRefreshInPlace() {
        var dismissed = false
        model.onDismiss = { dismissed = true }
        let toggle = ResultAction("Toggle", .custom("toggle"), keepsPanelOpen: true)
        first.results = [row("a"), row("b", actions: [toggle])]
        model.userEdited("x")
        model.moveSelection(by: 1)

        first.results = [row("b", actions: [toggle]), row("a")]  // the plugin's rows change
        model.performPrimary()
        #expect(!dismissed)
        #expect(effects.performed == [.custom("toggle")])
        #expect(first.log == ["didPerform Toggle b"])
        #expect(model.selectedItem?.result.id == "b")
        #expect(model.selection == 0)
    }

    @Test func openViewShowsTheViewAndRecordsHistoryWithoutAnEffect() {
        var dismissed = false
        model.onDismiss = { dismissed = true }
        second.results = [row("open", actions: [ResultAction("Open", .openView)])]
        second.viewRows = [row("entry")]
        model.userEdited("op")

        model.performPrimary()
        #expect(model.openView === second)
        #expect(model.query == "")
        #expect(shownIDs == ["entry"])
        #expect(!dismissed)
        #expect(effects.performed.isEmpty)
        #expect(history.entries == ["op"])
        #expect(usage.count(for: UsageStore.Key(pluginID: "second", itemID: "open")) == 1)
    }

    @Test func actionsInAViewRecordNoUsageOrHistory() {
        second.viewRows = [row("entry")]
        model.open(second)
        model.performPrimary()
        #expect(effects.performed == [.copy("entry")])
        #expect(second.log == ["didPerform Copy entry"])
        #expect(usage.isEmpty)
        #expect(history.entries.isEmpty)
    }

    @Test func actionsCountTowardStatisticsInSearchAndInViews() {
        first.results = [row("a")]
        second.viewRows = [row("entry")]
        model.userEdited("a")
        model.performPrimary()
        model.open(second)
        model.performSecondary()
        #expect(stats.topPlugins(in: .today).map(\.id) == ["first", "second"])
        // Neither fake keeps item statistics.
        #expect(stats.topItems(pluginID: "first", in: .all).isEmpty)
        #expect(stats.topItems(pluginID: "second", in: .all).isEmpty)
    }

    @Test func itemStatisticsOnlyForPluginsThatKeepThem() {
        first.tracksItemStatistics = true
        first.results = [ResultItem(id: "app", title: "App", icon: .file("/Applications/App.app"),
                                    actions: [ResultAction("Open", .copy("app"))], match: .prefix)]
        model.userEdited("a")
        model.performPrimary()
        #expect(stats.topItems(pluginID: "first", in: .today)
            == [UsageStats.ItemCount(id: "app", title: "App", iconPath: "/Applications/App.app", count: 1)])
    }

    @Test func openingAViewIsNotCounted() {
        second.results = [row("open", actions: [ResultAction("Open", .openView)])]
        model.userEdited("op")
        model.performPrimary()
        #expect(stats.topPlugins(in: .all).isEmpty)
    }

    // MARK: Subviews and forms

    private static let form = ViewLayout.form([
        FormField(id: "title", label: "Title", isRequired: true),
        FormField(id: "note", label: "Note", kind: .multiline),
    ])

    @Test func aSubviewOpenedFromTheSearchGoesBackToTheSearch() {
        second.subviewLayouts = ["form": Self.form]
        second.results = [row("create", actions: [ResultAction("Create", .openSubview(id: "form"))])]
        model.userEdited("cr")

        model.performPrimary()
        #expect(model.openView === second)
        #expect(model.openViewID == "form")
        #expect(model.openTitle == "Second View form")
        #expect(model.formFields?.map(\.id) == ["title", "note"])
        #expect(model.items.isEmpty)
        #expect(effects.performed.isEmpty)
        #expect(history.entries == ["cr"])
        #expect(usage.count(for: UsageStore.Key(pluginID: "second", itemID: "create")) == 1)

        model.closeView()
        #expect(model.openView == nil)
        #expect(model.openViewID == nil)
    }

    @Test func aSubviewOpenedFromThePluginsViewGoesBackToIt() {
        second.subviewLayouts = ["form": Self.form]
        second.viewRows = [row("new", actions: [ResultAction("New", .openSubview(id: "form"))])]
        model.open(second)
        model.performPrimary()
        #expect(model.openViewID == "form")

        model.closeView()
        #expect(model.openView === second)
        #expect(model.openViewID == nil)
        #expect(shownIDs == ["new"])
        model.closeView()
        #expect(model.openView == nil)
    }

    @Test func closingAllViewsLeavesASubviewForTheSearch() {
        second.subviewLayouts = ["form": Self.form]
        model.open(second)
        model.open(second, subview: "form")
        model.closeAllViews()
        #expect(model.openView == nil)
        #expect(model.openViewID == nil)
    }

    @Test func aListSubviewShowsItsRows() {
        second.viewRows = [row("entry")]
        model.open(second, subview: "list")
        #expect(model.formFields == nil)
        #expect(shownIDs == ["entry"])
    }

    @Test func submittingAFormChecksRequiredFieldsBeforeAskingThePlugin() {
        second.subviewLayouts = ["form": Self.form]
        model.open(second, subview: "form")
        #expect(model.submitForm(["title": " \n", "note": "n"]) == .invalid(fieldID: "title", message: "Title is required"))
        #expect(model.submitForm(["note": "n"]) == .invalid(fieldID: "title", message: "Title is required"))
        #expect(second.log.isEmpty)
        #expect(model.openViewID == "form")
    }

    @Test func aSavedFormOpensThePluginsViewWithItsMessage() {
        second.subviewLayouts = ["form": Self.form]
        second.onSubmit = { second.viewRows = [row("saved"), row("older")] }
        var noticeChanges = 0
        model.onNoticeChange = { noticeChanges += 1 }
        model.open(second, subview: "form")

        #expect(model.submitForm(["title": "T", "note": ""]) == .done(message: "Saved"))
        #expect(second.log == ["submit form note=,title=T"])
        #expect(model.openView === second)
        #expect(model.openViewID == nil)
        #expect(shownIDs == ["saved", "older"])
        #expect(model.notice == "Saved")
        #expect(noticeChanges == 1)

        model.moveSelection(by: 1)  // moving on clears it
        #expect(model.notice == nil)
    }

    @Test func aRejectedFormStaysOpen() {
        second.subviewLayouts = ["form": Self.form]
        second.formOutcome = .invalid(fieldID: nil, message: "Couldn't save")
        model.open(second, subview: "form")
        #expect(model.submitForm(["title": "T"]) == .invalid(fieldID: nil, message: "Couldn't save"))
        #expect(model.openViewID == "form")
        #expect(model.notice == nil)
    }

    @Test func submittingOutsideAFormDoesNothing() {
        model.open(second)
        #expect(model.submitForm(["title": "T"]) == nil)
        #expect(second.log.isEmpty)
    }

    // MARK: Destructive actions

    private static let delete = ResultAction("Delete", .custom("delete"), keepsPanelOpen: true, isDestructive: true)

    private func deletableRow(_ id: String) -> ResultItem {
        row(id, actions: [ResultAction("Copy", .copy(id)), ResultAction("Copy Twice", .copy(id + id)), Self.delete])
    }

    @Test func controlDeleteAsksOnceThenDeletesAndClampsTheSelection() {
        var dismissed = false
        model.onDismiss = { dismissed = true }
        var noticeChanges = 0
        model.onNoticeChange = { noticeChanges += 1 }
        second.viewRows = ["a", "b", "c"].map(deletableRow)
        effects.onPerform = { _ in second.viewRows.removeLast() }
        model.open(second)
        model.moveSelection(by: 2)

        #expect(model.performDestructive())
        #expect(model.pendingDeletion?.result.id == "c")
        #expect(noticeChanges == 1)
        #expect(effects.performed.isEmpty)
        #expect(second.log.isEmpty)

        #expect(model.performDestructive())
        #expect(effects.performed == [.custom("delete")])
        #expect(second.log == ["didPerform Delete c"])
        #expect(shownIDs == ["a", "b"])
        #expect(model.selection == 1)
        #expect(model.pendingDeletion == nil)
        #expect(!dismissed)
        #expect(usage.isEmpty)
        #expect(stats.topPlugins(in: .all).isEmpty)
    }

    @Test func aFailedDeletionShowsThePluginsMessage() {
        var noticeChanges = 0
        second.viewRows = ["a", "b"].map(deletableRow)
        second.destructiveFailure = "Couldn’t delete"
        model.open(second)
        model.moveSelection(by: 1)
        model.onNoticeChange = { noticeChanges += 1 }
        model.performDestructive()
        model.performDestructive()
        #expect(second.log == ["didPerform Delete b"])
        #expect(shownIDs == ["a", "b"])
        #expect(model.selection == 1)
        #expect(model.notice == "Couldn’t delete")
        #expect(noticeChanges == 2)  // the confirmation, then the failure
        model.moveSelection(by: -1)
        #expect(model.notice == nil)
    }

    @Test func aSuccessfulDeletionShowsNoNotice() {
        second.viewRows = ["a", "b"].map(deletableRow)
        model.open(second)
        model.performDestructive()
        model.performDestructive()
        #expect(model.notice == nil)
    }

    @Test func deletingTheLastRowLeavesNoSelection() {
        second.viewRows = [deletableRow("only")]
        effects.onPerform = { _ in second.viewRows = [] }
        model.open(second)
        model.performDestructive()
        model.performDestructive()
        #expect(model.items.isEmpty)
        #expect(model.selection == 0)
        #expect(model.selectedItem == nil)
    }

    @Test func confirmationIsForTheSameRowOnly() {
        second.viewRows = ["a", "b"].map(deletableRow)
        model.open(second)
        model.performDestructive()
        model.moveSelection(by: 1)
        #expect(model.pendingDeletion == nil)
        model.performDestructive()
        #expect(model.pendingDeletion?.result.id == "b")
        #expect(effects.performed.isEmpty)
    }

    @Test func typingOrARefreshCancelsTheConfirmation() {
        second.viewRows = [deletableRow("a")]
        model.open(second)
        model.performDestructive()
        model.userEdited("x")
        #expect(model.pendingDeletion == nil)

        model.performDestructive()
        model.refresh()
        #expect(model.pendingDeletion == nil)
        model.performDestructive()
        #expect(effects.performed.isEmpty)
    }

    @Test func returnNeverRunsADestructiveAction() {
        second.viewRows = [row("a", actions: [Self.delete])]
        model.open(second)
        model.performPrimary()
        #expect(effects.performed.isEmpty)
        #expect(second.log.isEmpty)
    }

    @Test func rowsWithoutADestructiveActionLeaveControlDeleteAlone() {
        second.viewRows = [row("a")]
        model.open(second)
        #expect(!model.performDestructive())
        #expect(model.pendingDeletion == nil)
        second.viewRows = []
        model.refresh()
        #expect(!model.performDestructive())  // nothing selected
    }

    @Test func viewShortcutLabelsOnlyTheRowThatOpensTheView() {
        model.viewShortcuts = ["second": "⌘C"]
        let opener = LauncherItem(pluginID: "second", result: row("open", actions: [ResultAction("Open", .openView)]))
        let other = LauncherItem(pluginID: "second", result: row("other"))
        #expect(model.shortcut(for: opener) == "⌘C")
        #expect(model.shortcut(for: other) == nil)
        model.open(second)
        #expect(model.shortcut(for: opener) == nil)
    }
}
