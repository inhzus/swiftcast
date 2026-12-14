import Foundation
import SQLiteData
import SwiftCastPluginKit
import Testing
@testable import SnippetPlugin

private struct LegacyRow {
    let id: Int64
    let title: String
    let content: String
    let keyword: String?

    init(_ id: Int64, _ title: String, _ content: String, _ keyword: String? = nil) {
        self.id = id
        self.title = title
        self.content = content
        self.keyword = keyword
    }
}

/// `snippets.db` files written by earlier versions, opened the way the app opens them.
@MainActor
final class LegacySnippetsTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "SwiftCastTests-\(UUID().uuidString)")
    private var url: URL { folder.appending(path: "snippets.db") }
    private let now = Date(timeIntervalSince1970: 2_000_000_000)

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The schema after the `addKeyword` migration, as found in the dev app's file.
    static let keywordSchema = """
        CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
        INSERT INTO grdb_migrations (identifier) VALUES ('baseline'), ('addKeyword');
        CREATE TABLE snippets (id INTEGER PRIMARY KEY, title TEXT NOT NULL, content TEXT NOT NULL,
            keyword TEXT NOT NULL DEFAULT '');
        """
    /// The schema before keywords.
    static let preKeywordSchema = """
        CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
        INSERT INTO grdb_migrations (identifier) VALUES ('baseline');
        CREATE TABLE snippets (id INTEGER PRIMARY KEY, title TEXT NOT NULL, content TEXT NOT NULL);
        """

    /// Writes a legacy file with plain SQL, as the old version did, and closes it.
    private func writeLegacyFile(_ schema: String, rows: [LegacyRow] = []) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in
            try db.execute(sql: schema)
            for row in rows {
                if let keyword = row.keyword {
                    try #sql("""
                        INSERT INTO snippets (id, title, content, keyword)
                        VALUES (\(bind: row.id), \(bind: row.title), \(bind: row.content), \(bind: keyword))
                        """).execute(db)
                } else {
                    try #sql("""
                        INSERT INTO snippets (id, title, content)
                        VALUES (\(bind: row.id), \(bind: row.title), \(bind: row.content))
                        """).execute(db)
                }
            }
        }
        try queue.close()
    }

    /// A fresh connection each call, the way the app opens the file.
    private func store() throws -> SnippetStore {
        SnippetStore(database: try SwiftCastPluginKit.Database(
            url: url, schema: SnippetPlugin.schema, migrations: SnippetPlugin.migrations))
    }

    private func tables() throws -> Set<String> {
        let queue = try DatabaseQueue(path: url.path)
        defer { try? queue.close() }
        return try queue.read { try Set(String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")) }
    }

    private func migrations() throws -> Set<String> {
        let queue = try DatabaseQueue(path: url.path)
        defer { try? queue.close() }
        return try queue.read { try Set(String.fetchAll($0, sql: "SELECT identifier FROM grdb_migrations")) }
    }

    @Test func theEmptyKeywordEraFileCanCreateReloadAndDelete() throws {
        try writeLegacyFile(Self.keywordSchema)
        let store = try store()
        #expect(store.isAvailable)
        #expect(store.snippets.isEmpty)

        let address = try store.add(title: "Address", content: "1 Main St", keyword: "addr", at: now).get()
        let note = try store.add(title: "Note", content: "n", keyword: nil, at: now.addingTimeInterval(1)).get()
        let reopened = try self.store()
        #expect(reopened.isAvailable)
        #expect(reopened.snippets.map(\.id) == [note.id, address.id])
        #expect(reopened.snippets.map(\.keyword) == [nil, "addr"])

        #expect(reopened.delete(id: address.id))
        #expect(try self.store().snippets.map(\.id) == [note.id])
        // A deleted ID isn't reused.
        let next = try reopened.add(title: "Next", content: "x", keyword: "addr", at: now.addingTimeInterval(2)).get()
        #expect(next.id > address.id)
        #expect(try self.store().snippets.map(\.title) == ["Next", "Note"])

        #expect(try tables().contains("snippets_legacy") == false)
        #expect(try migrations() == ["baseline", "addKeyword", "snippetsAddTimestamps"])
    }

    @Test func keywordEraRowsAreKeptWithEmptyAndConflictingKeywordsResolved() throws {
        try writeLegacyFile(Self.keywordSchema, rows: [
            LegacyRow(1, "Home", "1 Main St", "addr"),
            LegacyRow(2, "Blank", "b", ""),
            LegacyRow(3, "Spaces", "s", "  \n"),
            LegacyRow(5, "Work", "2 Office Rd", "ADDR"),  // ASCII clash, which NOCASE would reject
            LegacyRow(7, "Umlaut", "u", "Ärger"),
            LegacyRow(8, "Umlaut lower", "u2", "ärger"),  // non-ASCII clash, which only the store sees
            LegacyRow(9, "Sig", "\n  Best,\n  Me\n", " sig "),
        ])
        let store = try store()
        #expect(store.isAvailable)
        #expect(store.snippets.map(\.id) == [9, 8, 7, 5, 3, 2, 1])
        #expect(store.snippets.map(\.title) == ["Sig", "Umlaut lower", "Umlaut", "Work", "Spaces", "Blank", "Home"])
        #expect(store.snippets.map(\.keyword) == ["sig", nil, "Ärger", nil, nil, nil, "addr"])
        #expect(store.snippets.first?.content == "\n  Best,\n  Me\n")
        #expect(store.snippet(withKeyword: "ADDR")?.id == 1)

        #expect(store.add(title: "Dup", content: "d", keyword: "Addr") == .failure(.keywordTaken))
        let added = try store.add(title: "Work 2", content: "w", keyword: "work", at: now).get()
        #expect(added.id > 9)
        #expect(store.delete(id: 5))

        let reopened = try self.store()
        #expect(reopened.snippets.map(\.id) == [added.id, 9, 8, 7, 3, 2, 1])
        #expect(reopened.snippet(withKeyword: "work")?.id == added.id)
        #expect(try tables().contains("snippets_legacy") == false)
    }

    @Test func preKeywordRowsAreKeptWithoutKeywords() throws {
        try writeLegacyFile(Self.preKeywordSchema, rows: [LegacyRow(1, "A", "a"), LegacyRow(4, "B", "b")])
        let store = try store()
        #expect(store.isAvailable)
        #expect(store.snippets.map(\.id) == [4, 1])
        #expect(store.snippets.map(\.keyword) == [nil, nil])

        let added = try store.add(title: "C", content: "c", keyword: "k", at: now).get()
        #expect(added.id > 4)
        #expect(store.delete(id: 1))

        let reopened = try self.store()
        #expect(reopened.snippets.map(\.title) == ["C", "B"])
        #expect(reopened.snippet(withKeyword: "K")?.title == "C")
        #expect(try migrations() == ["baseline", "snippetsAddTimestamps"])
    }

    @Test func aCurrentFileIsLeftAsItIs() throws {
        // Written by this version before the migration existed: only the baseline is recorded.
        let first = SnippetStore(database: try SwiftCastPluginKit.Database(url: url, schema: SnippetPlugin.schema))
        let saved = try first.add(title: "Kept", content: "k", keyword: "kept", at: now).get()
        let store = try store()
        #expect(store.snippets == [saved])
        #expect(try migrations() == ["baseline", "snippetsAddTimestamps"])
    }

    @Test func unrecognizedSchemaWithExtraColumnsIsLeftUntouched() throws {
        let schema = """
            CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
            INSERT INTO grdb_migrations (identifier) VALUES ('baseline');
            CREATE TABLE snippets (id INTEGER PRIMARY KEY, title TEXT NOT NULL, content TEXT NOT NULL, extra TEXT);
            INSERT INTO snippets (id, title, content, extra) VALUES (1, 'A', 'a', 'keep');
            """
        try writeLegacyFile(schema)
        let store = try store()
        #expect(!store.isAvailable)
        #expect(store.snippets.isEmpty)

        let queue = try DatabaseQueue(path: url.path)
        defer { try? queue.close() }
        let columns = try queue.read { try Set($0.columns(in: "snippets").map { $0.name.lowercased() }) }
        let extra = try queue.read { try String.fetchOne($0, sql: "SELECT extra FROM snippets WHERE id = 1") }
        #expect(columns == ["id", "title", "content", "extra"])
        #expect(extra == "keep")
        #expect(try tables().contains("snippets_legacy") == false)
    }

    @Test func conflictingLegacyTableRollsBackMigration() throws {
        let schema = Self.keywordSchema + "\nCREATE TABLE snippets_legacy (id INTEGER PRIMARY KEY);"
        try writeLegacyFile(schema, rows: [LegacyRow(1, "Keep", "k", "kw")])
        #expect(throws: Error.self) {
            _ = try self.store()
        }
        #expect(try migrations() == ["baseline", "addKeyword"])
        let queue = try DatabaseQueue(path: url.path)
        defer { try? queue.close() }
        let title = try queue.read { try String.fetchOne($0, sql: "SELECT title FROM snippets WHERE id = 1") }
        #expect(title == "Keep")
        #expect(try tables().contains("snippets_legacy"))
    }
}
