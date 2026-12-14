import Foundation
import SQLiteData
import SwiftCastPluginKit

@Table("usage")
private struct RecordedUsage {
    @Column("plugin_id") let pluginID: String
    @Column("item_id") let itemID: String
    let count: Int
    @Column("last_used") let lastUsed: Double
}

/// Persists how often and how recently the user picked each row, from any plugin, to rank the
/// rows they reach for now first (frecency). Old picks fade with a one-week half-life.
/// Counts only actions run in search. The Statistics page reads `UsageStats` instead.
@MainActor
public final class UsageStore {
    /// A row: the plugin it came from and its ID there.
    public struct Key: Hashable, Sendable {
        public var pluginID: String
        public var itemID: String

        public init(pluginID: String, itemID: String) {
            self.pluginID = pluginID
            self.itemID = itemID
        }
    }

    struct Record: Equatable {
        var count: Int
        var lastUsed: Date
    }

    /// Highest boost a row can get.
    public static let maxBoost = 60
    static let halfLife: TimeInterval = 7 * 24 * 60 * 60

    private let database: SwiftCastPluginKit.Database
    /// All of `usage`, read once: `boost` runs for every row on every keystroke.
    private var records: [Key: Record] = [:]

    public init(database: SwiftCastPluginKit.Database) {
        self.database = database
        let rows = database.read { try RecordedUsage.fetchAll($0) } ?? []
        for row in rows {
            records[Key(pluginID: row.pluginID, itemID: row.itemID)] =
                Record(count: row.count, lastUsed: Date(timeIntervalSince1970: row.lastUsed))
        }
    }

    public var isEmpty: Bool { records.isEmpty }

    public func count(for key: Key) -> Int {
        records[key]?.count ?? 0
    }

    public func increment(_ key: Key, at now: Date = Date()) {
        self.import([UsageRecord(id: key.itemID, count: 1, lastUsed: now)], for: key.pluginID)
    }

    /// Adds usage a plugin kept before the app did, to whatever is recorded already.
    @discardableResult
    public func `import`(_ usage: [UsageRecord], for pluginID: String) -> Bool {
        let additions = usage.filter { $0.count > 0 }
        guard !additions.isEmpty else { return false }
        for addition in additions {
            let key = Key(pluginID: pluginID, itemID: addition.id)
            var record = records[key] ?? Record(count: 0, lastUsed: addition.lastUsed)
            record.count += addition.count
            record.lastUsed = max(record.lastUsed, addition.lastUsed)
            records[key] = record
        }
        let committed = database.write { db in
            for addition in additions {
                let timestamp = addition.lastUsed.timeIntervalSince1970
                try #sql("""
                    INSERT INTO usage (plugin_id, item_id, count, last_used)
                    VALUES (\(bind: pluginID), \(bind: addition.id), \(bind: addition.count), \(bind: timestamp))
                    ON CONFLICT (plugin_id, item_id) DO UPDATE SET
                        count = count + excluded.count, last_used = max(last_used, excluded.last_used)
                    """).execute(db)
            }
            return true
        }
        return committed == true && database.isPersistent
    }

    /// Forgets all usage.
    public func clear() {
        records = [:]
        database.write { try RecordedUsage.delete().execute($0) }
    }

    /// Up to `maxBoost` points: grows logarithmically with the pick count and halves for every
    /// week since the last pick. Zero for rows never picked.
    public func boost(for key: Key, at now: Date = Date()) -> Int {
        guard let record = records[key] else { return 0 }
        let age = max(now.timeIntervalSince(record.lastUsed), 0)
        let decay = pow(0.5, age / Self.halfLife)
        return min(Int(15 * log2(Double(record.count + 1)) * decay), Self.maxBoost)
    }
}
