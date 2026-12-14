import Foundation
import SQLiteData
import SwiftCastPluginKit

@Table("snippets")
private struct StoredSnippet {
    let id: Int64
    let title: String
    let content: String
    let keyword: String?
    @Column("created_at") let createdAt: Double
    @Column("updated_at") let updatedAt: Double
}

/// A saved piece of text.
struct Snippet: Equatable, Sendable {
    var id: Int64
    var title: String
    var content: String
    /// Typed alone in the search, it offers this snippet first. Unique, ignoring case.
    var keyword: String?
    var createdAt: Date
}

/// The user's snippets, newest first, persisted in the `Database`. Holds them all in memory,
/// since the view searches them on every keystroke.
///
/// A snippet is kept only once it's written: when the database can't be written (or only an
/// in-memory one could be opened), saving fails rather than keeping one that would be lost.
/// When the snippets can't be read at all, the store is unavailable: it shows none and
/// refuses every change, so it never writes over or beside snippets it can't see.
@MainActor
final class SnippetStore {
    /// Why a snippet wasn't saved.
    enum SaveError: Error, Equatable {
        case titleMissing
        case contentMissing
        case keywordHasSpaces
        /// Another snippet has the same keyword, ignoring case.
        case keywordTaken
        /// The database couldn't be written.
        case notSaved
        /// The snippets couldn't be read, so nothing is saved (see `isAvailable`).
        case unavailable
    }

    private let database: SwiftCastPluginKit.Database
    private(set) var snippets: [Snippet] = []
    /// Whether the saved snippets were read. When not, `snippets` is empty and nothing can be
    /// added or deleted.
    let isAvailable: Bool

    init(database: SwiftCastPluginKit.Database) {
        self.database = database
        if database.isFallback {
            isAvailable = false
            snippets = []
            return
        }
        let stored = database.read { db in
            try StoredSnippet.order { ($0.createdAt.desc(), $0.id.desc()) }.fetchAll(db).map { Self.snippet(from: $0) }
        }
        isAvailable = stored != nil
        snippets = stored ?? []
    }

    /// The snippet whose keyword is `keyword`, ignoring case and surrounding spaces.
    func snippet(withKeyword keyword: String) -> Snippet? {
        let key = Self.foldedKeyword(keyword.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !key.isEmpty else { return nil }
        return snippets.first { $0.keyword.map(Self.foldedKeyword) == key }
    }

    /// Saves a new snippet as the newest. The title and keyword are trimmed and a blank
    /// keyword means none; the content is kept exactly as typed.
    @discardableResult
    func add(title: String, content: String, keyword: String?, at now: Date = Date()) -> Result<Snippet, SaveError> {
        // Keywords can't be checked against snippets that weren't read.
        guard isAvailable else { return .failure(.unavailable) }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        guard !title.isEmpty else { return .failure(.titleMissing) }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.contentMissing) }
        if let keyword {
            guard !keyword.contains(where: { $0.isWhitespace }) else { return .failure(.keywordHasSpaces) }
            // Checked here too, so a taken keyword reads as such rather than as a failed write.
            guard snippet(withKeyword: keyword) == nil else { return .failure(.keywordTaken) }
        }
        guard database.isPersistent else { return .failure(.notSaved) }

        let timestamp = now.timeIntervalSince1970
        let savedID = database.write { db in
            if let keyword {
                try #sql("""
                    INSERT INTO snippets (title, content, keyword, created_at, updated_at)
                    VALUES (\(bind: title), \(bind: content), \(bind: keyword), \(bind: timestamp), \(bind: timestamp))
                    """).execute(db)
            } else {
                try #sql("""
                    INSERT INTO snippets (title, content, created_at, updated_at)
                    VALUES (\(bind: title), \(bind: content), \(bind: timestamp), \(bind: timestamp))
                    """).execute(db)
            }
            return db.lastInsertedRowID
        }
        guard let savedID else { return .failure(.notSaved) }
        let snippet = Snippet(id: savedID, title: title, content: content, keyword: keyword, createdAt: now)
        snippets.insert(snippet, at: 0)
        return .success(snippet)
    }

    /// Deletes the snippet `id`. Returns false, keeping it, when the database can't be written
    /// or the store is unavailable.
    @discardableResult
    func delete(id: Int64) -> Bool {
        guard isAvailable, snippets.contains(where: { $0.id == id }) else { return false }
        let deleted = database.write { db in
            try #sql("DELETE FROM snippets WHERE id = \(bind: id)").execute(db)
            return true
        }
        guard deleted == true else { return false }
        snippets.removeAll { $0.id == id }
        return true
    }

    /// How keywords are compared: ignoring case, in every script.
    nonisolated static func foldedKeyword(_ keyword: String) -> String {
        keyword.folding(options: [.caseInsensitive], locale: nil)
    }

    private static func snippet(from row: StoredSnippet) -> Snippet {
        Snippet(id: row.id, title: row.title, content: row.content, keyword: row.keyword?.nilIfEmpty,
                createdAt: Date(timeIntervalSince1970: row.createdAt))
    }
}

@Table("snippets_legacy")
private struct LegacySnippetKeyword {
    let id: Int64
    let keyword: String?
}

/// Earlier versions kept `snippets (id INTEGER PRIMARY KEY, title, content)` and later added
/// `keyword TEXT NOT NULL DEFAULT ''`, without timestamps, uniqueness or `AUTOINCREMENT`.
/// Their files have the `baseline` migration applied (and `addKeyword`, which this version
/// doesn't register), so the baseline never creates the current table in them.
enum LegacySnippets {
    /// Rebuilds a legacy `snippets` table as `SnippetPlugin.schema` in the migration's
    /// transaction, keeping every row and its ID. Leaves any other table as it is: the current
    /// one, or one it doesn't recognize, which the store then reports as unreadable.
    ///
    /// Legacy rows get the upgrade time as both timestamps, so they stay newest first by ID.
    /// A keyword is trimmed and a blank one becomes none. When keywords collide, ignoring case
    /// in every script, the oldest snippet keeps it and the others get none, since the current
    /// table allows each keyword once; their snippets are kept.
    static func upgrade(_ db: SQLiteData.Database) throws {
        guard try db.tableExists("snippets") else { return }
        let columns = Set(try db.columns(in: "snippets").map { $0.name.lowercased() })
        guard columns == ["id", "title", "content"] || columns == ["id", "title", "content", "keyword"] else { return }

        // Renaming first lets the schema create the new table under its own name, with its
        // AUTOINCREMENT counter. Fails, rolling back, if a table of that name is somehow left.
        try db.execute(sql: "ALTER TABLE snippets RENAME TO snippets_legacy")
        try db.execute(sql: SnippetPlugin.schema)
        let timestamp = Date().timeIntervalSince1970
        try db.execute(sql: """
            INSERT INTO snippets (id, title, content, keyword, created_at, updated_at)
            SELECT id, title, content, NULL, ?, ? FROM snippets_legacy ORDER BY id
            """, arguments: [timestamp, timestamp])

        var cleared = 0
        if columns.contains("keyword") {
            var taken = Set<String>()
            let rows = try LegacySnippetKeyword.order { $0.id }.fetchAll(db)
            for row in rows {
                guard let keyword = row.keyword?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !keyword.isEmpty else { continue }
                guard taken.insert(SnippetStore.foldedKeyword(keyword)).inserted else {
                    cleared += 1
                    continue
                }
                try db.execute(sql: "UPDATE snippets SET keyword = ? WHERE id = ?", arguments: [keyword, row.id])
            }
        }
        try db.execute(sql: "DROP TABLE snippets_legacy")

        let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM snippets") ?? 0
        Log.info("upgraded \(count) snippets from an earlier version; \(cleared) duplicate keywords cleared",
                 category: "snippets")
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
