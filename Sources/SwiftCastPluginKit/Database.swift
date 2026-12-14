import Foundation
import SQLiteData

/// Each plugin owns a file and its schema. App-wide stores share swiftcast.db.
/// Reads run synchronously and each write closure is a single transaction.
public final class Database {
    /// `~/Library/Application Support/<bundle ID>/`, the app's data folder. Databases live in
    /// its `db` folder; plugins keep their other files (such as images) in folders here too.
    public static var directory: URL {
        URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "io.zunish.swiftcast")
    }

    /// `<directory>/db/<name>.db`.
    public static func url(named name: String) -> URL {
        directory.appending(path: "db/\(name).db")
    }

    /// A schema change run once after the baseline, in order, each in its own transaction.
    /// Identifiers are recorded in the file, so never rename or reuse one.
    public struct Migration: Sendable {
        public let identifier: String
        public let migrate: @Sendable (SQLiteData.Database) throws -> Void

        public init(_ identifier: String, _ migrate: @escaping @Sendable (SQLiteData.Database) throws -> Void) {
            self.identifier = identifier
            self.migrate = migrate
        }
    }

    /// Opens `url(named: name)`. Falls back to an in-memory database, so its owner still works
    /// without saving.
    public static func open(_ name: String, schema: String, migrations: [Migration] = []) -> Database {
        do {
            return try Database(url: url(named: name), schema: schema, migrations: migrations)
        } catch {
            Log.error("can't open \(name).db (\(error)); changes won't be saved", category: "db")
            return try! Database(queue: DatabaseQueue(), schema: schema, migrations: migrations, isFallback: true)
        }
    }

    private let queue: DatabaseQueue
    public var isPersistent: Bool { queue.path != ":memory:" }
    /// Whether this database fell back to an in-memory store because opening or migrating the file failed.
    public let isFallback: Bool

    public convenience init(url: URL, schema: String, migrations: [Migration] = []) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.journalMode = .wal
        configuration.busyMode = .timeout(2)
        try self.init(
            queue: DatabaseQueue(path: url.path, configuration: configuration), schema: schema, migrations: migrations)
    }

    public static func inMemory(schema: String, migrations: [Migration] = []) -> Database {
        try! Database(queue: DatabaseQueue(), schema: schema, migrations: migrations)
    }

    private init(queue: DatabaseQueue, schema: String, migrations: [Migration], isFallback: Bool = false) throws {
        self.queue = queue
        self.isFallback = isFallback
        var migrator = DatabaseMigrator()
        // Legacy files already contain these tables. Adopt them in place, including
        // their existing row IDs and timestamps, and create any missing tables.
        migrator.registerMigration("baseline") { db in
            try db.execute(sql: schema)
        }
        // Identifiers recorded by older versions but not registered here are ignored.
        for migration in migrations {
            migrator.registerMigration(migration.identifier, migrate: migration.migrate)
        }
        try migrator.migrate(queue)
    }

    public func read<T>(_ body: (SQLiteData.Database) throws -> T) -> T? {
        do {
            return try queue.read(body)
        } catch {
            logFailure("read", error)
            return nil
        }
    }

    @discardableResult
    public func write<T>(_ body: (SQLiteData.Database) throws -> T) -> T? {
        do {
            return try queue.write(body)
        } catch {
            logFailure("write", error)
            return nil
        }
    }

    private func logFailure(_ operation: String, _ error: Error) {
        // Bound values and decoding errors can contain clipboard or search text.
        let reason = (error as? DatabaseError)?.resultCode.description ?? String(describing: type(of: error))
        Log.error("\(operation) failed (\(reason))", category: "db")
    }
}
