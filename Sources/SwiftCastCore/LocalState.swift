import Foundation
import SwiftCastPluginKit

/// Small values that belong to this Mac rather than to the user's settings, such as where the
/// panel sits on these displays: the `state` table of `swiftcast.db`.
@MainActor
public final class LocalState {
    private let database: Database

    public init(database: Database) {
        self.database = database
    }

    public func string(_ key: String) -> String? {
        database.rows("SELECT value FROM state WHERE key = ?", [.text(key)]).first?["value"].text
    }

    /// Saves `value` under `key`; `nil` removes it.
    public func set(_ value: String?, forKey key: String) {
        if let value {
            database.execute("INSERT OR REPLACE INTO state (key, value) VALUES (?, ?)", [.text(key), .text(value)])
        } else {
            database.execute("DELETE FROM state WHERE key = ?", [.text(key)])
        }
    }

    /// The value saved under `key` as JSON, or `nil` when there's none or it doesn't decode.
    public func value<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        string(key).flatMap { try? JSONDecoder().decode(type, from: Data($0.utf8)) }
    }

    public func setValue(_ value: some Encodable, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        set(String(decoding: data, as: UTF8.self), forKey: key)
    }
}
