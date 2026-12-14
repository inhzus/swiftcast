import Foundation
import SQLiteData
import SwiftCastPluginKit
import Testing
@testable import SwiftCastCore

@MainActor
struct AppDatabaseTests {
    @Test func adoptsExistingHistoryUsageStatisticsAndState() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "SwiftCastTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "swiftcast.db")

        // A pre-migration file. Tied timestamps must still sort by the original rowid.
        try DatabaseQueue(path: url.path).write { db in
            try db.execute(sql: AppDatabase.schema)
            try db.execute(sql: """
                INSERT INTO query_history VALUES ('first', 100.5), ('second', 100.5);
                INSERT INTO usage VALUES ('apps', 'app', 3, 100.5);
                INSERT INTO daily_plugin_usage VALUES ('2026-03-15', 'apps', 3);
                INSERT INTO daily_item_usage VALUES ('2026-03-15', 'apps', 'app', 'App', NULL, 3);
                INSERT INTO state VALUES ('position', 'saved');
                """)
        }

        let database = try SwiftCastPluginKit.Database(url: url, schema: AppDatabase.schema)
        #expect(QueryHistory(database: database).entries == ["second", "first"])
        let key = UsageStore.Key(pluginID: "apps", itemID: "app")
        let usage = UsageStore(database: database)
        #expect(usage.boost(for: key, at: Date(timeIntervalSince1970: 100.5)) == 30)
        let stats = UsageStats(database: database)
        #expect(stats.topPlugins(in: .all) == [.init(id: "apps", count: 3)])
        #expect(stats.topItems(pluginID: "apps", in: .all) == [
            .init(id: "app", title: "App", iconPath: nil, count: 3),
        ])
        #expect(LocalState(database: database).string("position") == "saved")

        usage.increment(key)
        let reopened = try SwiftCastPluginKit.Database(url: url, schema: AppDatabase.schema)
        #expect(UsageStore(database: reopened).count(for: key) == 4)
    }
}
