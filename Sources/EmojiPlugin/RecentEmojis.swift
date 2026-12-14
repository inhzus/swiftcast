import Foundation
import SQLiteData
import SwiftCastPluginKit

@Table("recents")
private struct RecentEmoji {
    let emoji: String
    let count: Int
    @Column("used_at") let usedAt: Double
}

/// The emoji the user picked, most recent first, with how often, kept in the `Database`.
@MainActor
final class RecentEmojis {
    struct Entry: Equatable {
        var glyph: String
        var count: Int
        var usedAt: Date
    }

    private let database: SwiftCastPluginKit.Database
    /// Most recent first.
    private(set) var entries: [Entry] = []

    init(database: SwiftCastPluginKit.Database) {
        self.database = database
        entries = database.read { db in
            try RecentEmoji.order { $0.usedAt.desc() }.fetchAll(db).map {
                Entry(glyph: $0.emoji, count: $0.count, usedAt: Date(timeIntervalSince1970: $0.usedAt))
            }
        } ?? []
    }

    /// How often `glyph` was picked.
    func count(of glyph: String) -> Int {
        entries.first { $0.glyph == glyph }?.count ?? 0
    }

    func record(_ glyph: String, at date: Date = Date()) {
        let count = count(of: glyph) + 1
        entries.removeAll { $0.glyph == glyph }
        entries.insert(Entry(glyph: glyph, count: count, usedAt: date), at: 0)
        database.write { db in
            try #sql("""
                INSERT INTO recents (emoji, count, used_at) VALUES (\(bind: glyph), 1, \(bind: date.timeIntervalSince1970))
                ON CONFLICT(emoji) DO UPDATE SET count = count + 1, used_at = excluded.used_at
                """).execute(db)
        }
    }

    func clear() {
        entries = []
        database.write { try RecentEmoji.delete().execute($0) }
    }
}
