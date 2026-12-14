import Foundation
import SwiftCastPluginKit
import Testing
@testable import SnippetPlugin

@MainActor
final class SnippetStoreTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "SwiftCastTests-\(UUID().uuidString)")

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A fresh connection to the same file each call, so reads after reopening come from disk.
    private func store() -> SnippetStore {
        SnippetStore(database: try! Database(url: folder.appending(path: "snippets.db"), schema: SnippetPlugin.schema))
    }

    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func savesNewestFirstAndPersists() throws {
        let store = store()
        let first = try store.add(title: "Address", content: "1 Main St", keyword: "addr", at: now).get()
        _ = try store.add(title: "Email", content: "me@example.com", keyword: nil, at: now.addingTimeInterval(1)).get()
        #expect(first.id > 0)
        #expect(store.snippets.map(\.title) == ["Email", "Address"])
        let reopened = self.store()
        #expect(reopened.snippets.map(\.title) == ["Email", "Address"])
        #expect(reopened.snippets.map(\.keyword) == [nil, "addr"])
        #expect(reopened.snippets.last?.content == "1 Main St")
    }

    @Test func trimsTitleAndKeywordButKeepsContentAsTyped() throws {
        let saved = try store().add(title: "  Sig \n", content: "\n  Best,\n  Me\n", keyword: "  ", at: now).get()
        #expect(saved.title == "Sig")
        #expect(saved.content == "\n  Best,\n  Me\n")
        #expect(saved.keyword == nil)
        #expect(store().snippets.first?.content == "\n  Best,\n  Me\n")
    }

    @Test func rejectsMissingFieldsAndKeywordsWithSpaces() {
        let store = store()
        #expect(store.add(title: " ", content: "x", keyword: nil) == .failure(.titleMissing))
        #expect(store.add(title: "T", content: " \n ", keyword: nil) == .failure(.contentMissing))
        #expect(store.add(title: "T", content: "x", keyword: "two words") == .failure(.keywordHasSpaces))
        #expect(store.snippets.isEmpty)
    }

    @Test func keywordsAreUniqueIgnoringCase() throws {
        let store = store()
        _ = try store.add(title: "A", content: "a", keyword: "Addr", at: now).get()
        #expect(store.add(title: "B", content: "b", keyword: "aDDR") == .failure(.keywordTaken))
        // Beyond ASCII too, which SQLite's NOCASE doesn't fold.
        _ = try store.add(title: "C", content: "c", keyword: "Ärger", at: now).get()
        #expect(store.add(title: "D", content: "d", keyword: "ärger") == .failure(.keywordTaken))
        #expect(store.snippet(withKeyword: " ADDR ")?.title == "A")
        #expect(store.snippet(withKeyword: "add") == nil)
        #expect(store.snippets.count == 2)
    }

    @Test func deletesFromMemoryAndDisk() throws {
        let store = store()
        let kept = try store.add(title: "Keep", content: "k", keyword: nil, at: now).get()
        let gone = try store.add(title: "Gone", content: "g", keyword: "g", at: now.addingTimeInterval(1)).get()
        #expect(store.delete(id: gone.id))
        #expect(store.snippets.map(\.id) == [kept.id])
        #expect(self.store().snippets.map(\.id) == [kept.id])
        #expect(!store.delete(id: gone.id))
        // Its keyword is free again.
        #expect((try? store.add(title: "New", content: "n", keyword: "g").get()) != nil)
    }

    @Test func refusesToSaveWithoutAFileRatherThanKeepingItInMemory() {
        let store = SnippetStore(database: .inMemory(schema: SnippetPlugin.schema))
        #expect(store.add(title: "T", content: "x", keyword: nil) == .failure(.notSaved))
        #expect(store.snippets.isEmpty)
    }

    @Test func aFailedWriteIsNotASave() throws {
        let store = store()
        // Another connection takes the keyword behind the store's back, so only the
        // database's UNIQUE constraint can catch it and the write fails.
        _ = try self.store().add(title: "Other", content: "o", keyword: "dup", at: now).get()
        #expect(store.add(title: "Mine", content: "m", keyword: "DUP") == .failure(.notSaved))
        #expect(store.snippets.isEmpty)
    }

    @Test func aFailedDeleteKeepsTheSnippet() throws {
        let store = SnippetStore(database: try Database(
            url: folder.appending(path: "snippets.db"), schema: SnippetPlugin.schema + Self.refuseDeletes))
        let kept = try store.add(title: "Kept", content: "k", keyword: nil, at: now).get()
        #expect(!store.delete(id: kept.id))
        #expect(store.snippets.map(\.id) == [kept.id])
    }

    @Test func anUnreadableStoreIsUnavailableAndRefusesChanges() throws {
        let store = SnippetStore(database: try Database(
            url: folder.appending(path: "snippets.db"), schema: Self.unreadableSchema))
        #expect(!store.isAvailable)
        #expect(store.snippets.isEmpty)
        #expect(store.add(title: "T", content: "x", keyword: nil) == .failure(.unavailable))
        #expect(!store.delete(id: 1))
        #expect(self.store().isAvailable == false)
    }

    @Test func deletedIDsAreNeverReused() throws {
        let store = store()
        _ = try store.add(title: "Old", content: "o", keyword: nil, at: now).get()
        let newest = try store.add(title: "Newest", content: "n", keyword: "k", at: now.addingTimeInterval(1)).get()
        #expect(store.delete(id: newest.id))
        let next = try store.add(title: "Next", content: "x", keyword: nil, at: now.addingTimeInterval(2)).get()
        #expect(next.id > newest.id)
    }

    /// A trigger that makes every delete fail, as a write error would.
    static let refuseDeletes = """
        CREATE TRIGGER refuse_deletes BEFORE DELETE ON snippets BEGIN SELECT RAISE(ABORT, 'refused'); END;
        """
    /// A `snippets` table missing the columns the store reads, so reading it fails.
    static let unreadableSchema = "CREATE TABLE snippets (id INTEGER PRIMARY KEY);"
}

@MainActor
final class SnippetPluginTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "SwiftCastTests-\(UUID().uuidString)")
    private let plugin: SnippetPlugin

    init() {
        plugin = SnippetPlugin(database: try! Database(
            url: folder.appending(path: "snippets.db"), schema: SnippetPlugin.schema))
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    private func save(_ title: String, _ content: String, keyword: String? = nil) {
        var values = ["title": title, "content": content]
        values["keyword"] = keyword
        #expect(plugin.submitForm(viewID: SnippetPlugin.createViewID, values: values) == .done(message: "Snippet saved"))
    }

    @Test func offersSearchAndCreateRows() {
        let rows = plugin.results(for: "snip")
        #expect(rows.map(\.title) == ["Search Snippets", "Create Snippet"])
        #expect(rows.map { $0.actions.first?.effect } == [.openView, .openSubview(id: SnippetPlugin.createViewID)])
        #expect(plugin.results(for: "create").map(\.title) == ["Create Snippet"])
        #expect(plugin.results(for: "xyz").isEmpty)
    }

    @Test func anExactKeywordOffersTheSnippetInTheSearch() {
        save("Home address", "1 Main St", keyword: "addr")
        let rows = plugin.results(for: "ADDR")
        #expect(rows.count == 1)
        #expect(rows.first?.title == "Home address")
        #expect(rows.first?.match == .exact)
        #expect(rows.first?.actions == [ResultAction("Paste", .paste("1 Main St")), ResultAction("Copy", .copy("1 Main St"))])
        #expect(plugin.results(for: "add").isEmpty)
    }

    @Test func viewRanksKeywordThenTitleThenKeywordPrefixThenContent() {
        save("Mentions the word in content", "see address book")  // content only
        save("Prefix", "p", keyword: "addressee")                 // keyword prefix
        save("Address", "a")                                      // title
        save("Exact", "e", keyword: "address")                    // exact keyword
        #expect(plugin.viewResults(for: "address").map(\.title)
            == ["Exact", "Address", "Prefix", "Mentions the word in content"])
        #expect(plugin.viewResults(for: "").map(\.title)
            == ["Exact", "Address", "Prefix", "Mentions the word in content"])  // newest first
        #expect(plugin.viewResults(for: "zzz").isEmpty)
    }

    @Test func contentSearchIgnoresCaseAndDiacritics() {
        save("Note", "Crème Brûlée recipe")
        #expect(plugin.viewResults(for: "creme brulee").map(\.title) == ["Note"])
    }

    @Test func viewRowsPasteCopyAndDeleteOnlyOnConfirmation() {
        save("Sig", "Best,\nMe")
        let row = plugin.viewResults(for: "").first
        #expect(row?.preview == .text("Best,\nMe"))
        #expect(row?.actions.map(\.title) == ["Paste", "Copy", "Delete"])
        #expect(row?.actions.map(\.isDestructive) == [false, false, true])
        #expect(row?.actions.last?.keepsPanelOpen == true)
        #expect(plugin.previewDetail(for: row!) == "8 characters")
    }

    @Test func deletingRemovesTheSnippet() {
        save("Gone", "g", keyword: "g")
        let row = plugin.viewResults(for: "").first!
        #expect(plugin.didPerformDestructive(row.actions[2], on: row) == nil)
        #expect(plugin.viewResults(for: "").isEmpty)
        #expect(plugin.results(for: "g").isEmpty)
        // A stale row of a snippet already gone reports nothing.
        #expect(plugin.didPerformDestructive(row.actions[2], on: row) == nil)
    }

    @Test func aFailedDeleteKeepsTheRowAndSaysSo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwiftCastTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let plugin = SnippetPlugin(database: try Database(
            url: folder.appending(path: "snippets.db"),
            schema: SnippetPlugin.schema + SnippetStoreTests.refuseDeletes))
        #expect(plugin.submitForm(viewID: SnippetPlugin.createViewID, values: ["title": "Kept", "content": "k"])
            == .done(message: "Snippet saved"))
        let row = try #require(plugin.viewResults(for: "").first)
        #expect(plugin.didPerformDestructive(row.actions[2], on: row) == "Couldn’t delete the snippet")
        #expect(plugin.viewResults(for: "").map(\.title) == ["Kept"])
    }

    @Test func anUnreadableDatabaseShowsUnavailableAndSavesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwiftCastTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let plugin = SnippetPlugin(database: try Database(
            url: folder.appending(path: "snippets.db"), schema: SnippetStoreTests.unreadableSchema))
        #expect(plugin.results(for: "snip").first?.detail == "Couldn’t load snippets")
        #expect(plugin.submitForm(viewID: SnippetPlugin.createViewID, values: ["title": "T", "content": "x"])
            == .invalid(fieldID: nil, message: "Couldn’t load snippets"))
        let stale = plugin.item(for: Snippet(id: 1, title: "T", content: "x", createdAt: .now))
        #expect(plugin.didPerformDestructive(stale.actions[2], on: stale) == "Couldn’t load snippets")
    }

    @Test func formHasTitleContentAndOptionalKeyword() {
        #expect(plugin.viewTitle(for: SnippetPlugin.createViewID) == "Create Snippet")
        #expect(plugin.viewTitle(for: "other") == "Snippets")
        #expect(plugin.viewLayout == .list)
        guard case .form(let fields) = plugin.viewLayout(for: SnippetPlugin.createViewID) else {
            Issue.record("not a form")
            return
        }
        #expect(fields.map(\.id) == ["title", "content", "keyword"])
        #expect(fields.map(\.isRequired) == [true, true, false])
        #expect(fields.map(\.kind) == [.line, .multiline, .line])
    }

    @Test func formErrorsPointAtTheirField() {
        save("A", "a", keyword: "k")
        let submit = { (values: [String: String]) in
            self.plugin.submitForm(viewID: SnippetPlugin.createViewID, values: values)
        }
        #expect(submit(["title": "B", "content": "b", "keyword": "K"])
            == .invalid(fieldID: "keyword", message: "Another snippet already uses this keyword"))
        #expect(submit(["title": "B", "content": "b", "keyword": "a b"])
            == .invalid(fieldID: "keyword", message: "A keyword can’t contain spaces"))
        #expect(submit(["title": "", "content": "b"]) == .invalid(fieldID: "title", message: "Title is required"))
        #expect(submit(["title": "B", "content": ""]) == .invalid(fieldID: "content", message: "Content is required"))
        #expect(SnippetPlugin.outcome(for: .notSaved) == .invalid(fieldID: nil, message: "Couldn’t save the snippet"))
        #expect(plugin.store.snippets.count == 1)
    }

    @Test func rowsArentCountedByName() {
        #expect(!plugin.tracksItemStatistics)
    }
}
