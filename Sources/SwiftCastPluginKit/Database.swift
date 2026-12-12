import Foundation
import SQLite3

/// A SQLite database file with its own schema. Each plugin opens its own, named after its
/// `id`, and owns its tables; the app keeps its search history in another. Databases hold data
/// that belongs to this Mac (history, usage, what the app changed here); settings the user
/// chooses go in `UserDefaults` (see `PluginPreferences`).
///
/// There are no migrations: the schema is applied on every open, so it must only use
/// `CREATE … IF NOT EXISTS`. After changing a table, delete the `.db` to start over.
public final class Database {
    public enum Value: Equatable, Sendable {
        case int(Int64)
        case double(Double)
        case text(String)
        case null

        public var int: Int64? { if case .int(let value) = self { value } else { nil } }
        public var double: Double? {
            switch self {
            case .double(let value): value
            case .int(let value): Double(value)
            default: nil
            }
        }
        public var text: String? { if case .text(let value) = self { value } else { nil } }
    }

    /// One row of a query's result, read by column position or name.
    public struct Row: Equatable, Sendable {
        public let values: [Value]
        /// Column names, shared by every row of a result.
        public let columns: [String]

        public init(values: [Value], columns: [String]) {
            self.values = values
            self.columns = columns
        }

        public subscript(index: Int) -> Value {
            values.indices.contains(index) ? values[index] : .null
        }

        /// The value of the column named `column`; `.null` when there's no such column.
        public subscript(column: String) -> Value {
            columns.firstIndex(of: column).map { self[$0] } ?? .null
        }
    }

    public struct Error: Swift.Error, CustomStringConvertible {
        public let description: String
    }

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

    private let db: OpaquePointer
    /// A statement failed inside the current `transaction`, which then rolls back.
    private var transactionFailed = false

    public convenience init(url: URL, schema: String) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try self.init(path: url.path, schema: schema)
    }

    /// A database that lives only as long as this object: for tests, and as a fallback when
    /// the file can't be opened.
    public static func inMemory(schema: String) -> Database {
        // Opening an in-memory database only fails when SQLite can't allocate memory.
        try! Database(path: ":memory:", schema: schema)
    }

    private init(path: String, schema: String) throws {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory"
            sqlite3_close(handle)
            throw Error(description: "open \(path): \(message)")
        }
        db = handle
        execute("PRAGMA journal_mode = WAL")
        try apply(schema)
    }

    deinit {
        sqlite3_close(db)
    }

    /// The rowid of the last row inserted through this connection.
    public var lastInsertRowID: Int64 {
        sqlite3_last_insert_rowid(db)
    }

    /// Creates whatever tables of `schema` don't exist yet, all or none.
    private func apply(_ schema: String) throws {
        try exec("BEGIN")
        do {
            try exec(schema)
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// Runs one or more statements with no bindings, throwing on the first failure.
    private func exec(_ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(message)
            throw Error(description: text)
        }
    }

    /// Runs a statement that returns no rows, and returns whether it succeeded. Failures are
    /// logged: callers keep their in-memory state, so a failed write costs persistence, not
    /// the feature.
    @discardableResult
    public func execute(_ sql: String, _ bindings: [Value] = []) -> Bool {
        run(sql, bindings) != nil
    }

    /// Runs a statement and returns every row it produces. On an error it logs and returns
    /// no rows, and an enclosing `transaction` rolls back.
    @discardableResult
    public func rows(_ sql: String, _ bindings: [Value] = []) -> [Row] {
        run(sql, bindings) ?? []
    }

    /// The statement's rows, or `nil` when it failed.
    private func run(_ sql: String, _ bindings: [Value]) -> [Row]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            fail(sql)
            return nil
        }
        defer { sqlite3_finalize(statement) }

        for (index, value) in bindings.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .int(let int): sqlite3_bind_int64(statement, position, int)
            case .double(let double): sqlite3_bind_double(statement, position, double)
            // With its byte length, so text with a NUL in it isn't cut short there.
            case .text(let text):
                _ = text.withCString {
                    sqlite3_bind_text64(statement, position, $0, sqlite3_uint64(text.utf8.count), Self.transient,
                                        UInt8(SQLITE_UTF8))
                }
            case .null: sqlite3_bind_null(statement, position)
            }
        }

        let count = sqlite3_column_count(statement)
        let columns = (0..<count).map { String(cString: sqlite3_column_name(statement, $0)) }
        var result: [Row] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append(Row(values: (0..<count).map { column in
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_INTEGER: .int(sqlite3_column_int64(statement, column))
                    case SQLITE_FLOAT: .double(sqlite3_column_double(statement, column))
                    case SQLITE_TEXT: .text(Self.text(statement, column))
                    default: .null
                    }
                }, columns: columns))
            case SQLITE_DONE:
                return result
            default:
                fail(sql)
                return nil
            }
        }
    }

    /// A text column's value, read by its byte length rather than up to the first NUL.
    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, column) else { return "" }
        let length = Int(sqlite3_column_bytes(statement, column))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: length), as: UTF8.self)
    }

    /// Runs `body` in one transaction, so its writes land together and cost one sync. Rolls
    /// back if `body` throws or any statement in it fails, and returns whether it committed.
    @discardableResult
    public func transaction(_ body: () throws -> Void) rethrows -> Bool {
        execute("BEGIN")
        transactionFailed = false
        do {
            try body()
        } catch {
            execute("ROLLBACK")
            throw error
        }
        guard !transactionFailed else {
            transactionFailed = false
            execute("ROLLBACK")
            return false
        }
        execute("COMMIT")
        return !transactionFailed
    }

    private func fail(_ sql: String) {
        transactionFailed = true
        Log.error("SQLite error \(String(cString: sqlite3_errmsg(db))) in: \(sql)", category: "db")
    }

    /// Tells SQLite to copy bound text, since Swift's temporary C string doesn't outlive the call.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
