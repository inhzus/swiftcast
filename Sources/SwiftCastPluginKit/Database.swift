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

    /// Opens `url(named: name)`. Falls back to an in-memory database, so its owner still works
    /// without saving.
    public static func open(_ name: String, schema: String) -> Database {
        do {
            return try Database(url: url(named: name), schema: schema)
        } catch {
            Log.error("can't open \(name).db (\(error)); changes won't be saved", category: "db")
            return inMemory(schema: schema)
        }
    }

    private let queue: DatabaseQueue
    public var isPersistent: Bool { queue.path != ":memory:" }

    public convenience init(url: URL, schema: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.journalMode = .wal
        configuration.busyMode = .timeout(2)
        try self.init(queue: DatabaseQueue(path: url.path, configuration: configuration), schema: schema)
    }

    public static func inMemory(schema: String) -> Database {
        try! Database(queue: DatabaseQueue(), schema: schema)
    }

    private init(queue: DatabaseQueue, schema: String) throws {
        self.queue = queue
        var migrator = DatabaseMigrator()
        // Legacy files already contain these tables. Adopt them in place, including
        // their existing row IDs and timestamps, and create any missing tables.
        migrator.registerMigration("baseline") { db in
            try db.execute(sql: schema)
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
