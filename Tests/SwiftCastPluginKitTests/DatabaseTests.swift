import Foundation
import SQLiteData
import Testing
@testable import SwiftCastPluginKit

struct DatabaseTests {
    private typealias Database = SwiftCastPluginKit.Database
    private let url = FileManager.default.temporaryDirectory.appending(path: "SwiftCastTests-\(UUID()).db")
    private let schema = "CREATE TABLE IF NOT EXISTS items (name TEXT PRIMARY KEY, count INTEGER, score REAL)"

    @Test func adoptsLegacyRowsOnce() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let legacy = try DatabaseQueue(path: url.path)
        try legacy.write { db in
            try db.execute(sql: schema)
            try db.execute(sql: "INSERT INTO items (rowid, name) VALUES (42, 'existing')")
        }
        try legacy.close()
        for _ in 0..<2 {
            let database = try Database(url: url, schema: schema)
            let id = database.read { db in
                try #sql("SELECT rowid FROM items WHERE name = 'existing' AND score IS NULL", as: Int.self)
                    .fetchAll(db)
            }
            #expect(id == [42])
            let migrations = database.read { db in
                try #sql("SELECT identifier FROM grdb_migrations", as: String.self).fetchAll(db)
            }
            #expect(migrations == ["baseline"])
        }
    }

    @Test func badSchemaFailsToOpen() {
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: DatabaseError.self) { try Database(url: url, schema: "CREATE TABLE") }
    }

    @Test func valuesRoundTripThroughTheFile() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let texts = ["", "abc", "a\u{0}b", "中文👍🏽"]
        let ids = try Database(url: url, schema: schema).write { db in
            try texts.map { text in
                try #sql("INSERT INTO items VALUES (\(bind: text), 3, 1.5)").execute(db)
                return db.lastInsertedRowID
            }
        }
        #expect(ids == [1, 2, 3, 4])
        let rows = try Database(url: url, schema: schema).read { db in
            try #sql("SELECT name FROM items WHERE count = 3 AND score = 1.5 ORDER BY rowid", as: String.self)
                .fetchAll(db)
        }
        #expect(rows == texts)
    }

    @Test func badStatementReturnsNil() {
        let result = Database.inMemory(schema: schema).read { db in
            try #sql("SELECT name FROM missing", as: String.self).fetchAll(db)
        }
        #expect(result == nil)
    }

    @Test func failedWriteRollsBackAndNextWriteSucceeds() {
        let database = Database.inMemory(schema: schema)
        let failed = database.write { db in
            try #sql("INSERT INTO items (name) VALUES ('a')").execute(db)
            try #sql("INSERT INTO items (name) VALUES ('a')").execute(db)
            return db.lastInsertedRowID
        }
        #expect(failed == nil)
        let id = database.write { db in
            try #sql("INSERT INTO items (name) VALUES ('a')").execute(db)
            return db.lastInsertedRowID
        }
        #expect(id == 1)
    }

    @Test func transactionRollsBackWhenTheBodyThrows() {
        struct Stop: Error {}
        let database = Database.inMemory(schema: schema)
        database.write { db -> Void in
            try #sql("INSERT INTO items (name) VALUES ('a')").execute(db)
            throw Stop()
        }
        let rows = database.read { db in try #sql("SELECT name FROM items", as: String.self).fetchAll(db) }
        #expect(rows == [])
    }
}
