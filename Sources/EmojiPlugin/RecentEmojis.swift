import Foundation
import SwiftCastPluginKit

/// The emoji the user picked, most recent first, with how often, kept in the `Database`.
@MainActor
final class RecentEmojis {
    struct Entry: Equatable {
        var glyph: String
        var count: Int
        var usedAt: Date
    }

    private let database: Database
    /// Most recent first.
    private(set) var entries: [Entry] = []

    init(database: Database) {
        self.database = database
        entries = database.rows("SELECT emoji, count, used_at FROM recents ORDER BY used_at DESC").compactMap { row in
            guard let glyph = row["emoji"].text, let count = row["count"].int, let usedAt = row["used_at"].double
            else { return nil }
            return Entry(glyph: glyph, count: Int(count), usedAt: Date(timeIntervalSince1970: usedAt))
        }
    }

    /// How often `glyph` was picked.
    func count(of glyph: String) -> Int {
        entries.first { $0.glyph == glyph }?.count ?? 0
    }

    func record(_ glyph: String, at date: Date = Date()) {
        let count = count(of: glyph) + 1
        entries.removeAll { $0.glyph == glyph }
        entries.insert(Entry(glyph: glyph, count: count, usedAt: date), at: 0)
        database.execute("""
            INSERT INTO recents (emoji, count, used_at) VALUES (?, 1, ?)
            ON CONFLICT(emoji) DO UPDATE SET count = count + 1, used_at = excluded.used_at
            """, [.text(glyph), .double(date.timeIntervalSince1970)])
    }

    func clear() {
        entries = []
        database.execute("DELETE FROM recents")
    }
}
