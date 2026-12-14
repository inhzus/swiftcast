import CryptoKit
import Foundation
import ImageIO
import SQLiteData
import SwiftCastPluginKit

@Table("entries")
private struct StoredClip {
    let id: Int64
    let kind: String
    let text: String?
    @Column("image_file") let imageFile: String?
    let width: Int?
    let height: Int?
    let hash: String
    @Column("copied_at") let copiedAt: Double
}

/// Something copied, ready to store.
enum Clip: Equatable, Sendable {
    case text(String)
    /// PNG data.
    case image(Data)
}

/// The clipboard history, newest first, persisted in the `Database` with images as PNG
/// files in `imageDirectory`. Holds every entry in memory, since the view searches them on
/// every keystroke.
@MainActor
final class ClipboardStore {
    struct Entry: Equatable {
        enum Content: Equatable, Sendable {
            case text(String)
            case image(file: String, width: Int, height: Int)
        }

        var id: Int64
        var content: Content
        var hash: String
        var copiedAt: Date
    }

    static let defaultMaxItems = 1000
    static let maxItemsRange = 1...999_999

    private let database: SwiftCastPluginKit.Database
    let imageDirectory: URL
    private(set) var entries: [Entry] = []
    /// IDs for entries the database failed to save, which stay in memory only.
    private var nextUnsavedID: Int64 = -1

    /// Most entries kept; older ones are deleted, now and as new ones arrive.
    /// Saved in `PluginPreferences` as `clipboard = { maxItems = …; }`.
    var maxItems: Int {
        didSet {
            guard maxItems != oldValue else { return }
            if maxItems != Self.savedMaxItems(preferences) {
                preferences.set(maxItems == Self.defaultMaxItems ? nil : maxItems, forKey: "maxItems")
            }
            prune()
        }
    }

    private let preferences: PluginPreferences
    private var observer: DefaultsObserver?

    init(database: SwiftCastPluginKit.Database, preferences: PluginPreferences, imageDirectory: URL) {
        self.database = database
        self.preferences = preferences
        self.imageDirectory = imageDirectory
        maxItems = Self.savedMaxItems(preferences)
        entries = database.read { db in
            try StoredClip.order { ($0.copiedAt.desc(), $0.id.desc()) }.fetchAll(db).compactMap(Self.entry)
        } ?? []
        // Picks up edits made outside the app; the app's own writes find nothing changed.
        observer = preferences.observe { [weak self] in
            guard let self else { return }
            maxItems = Self.savedMaxItems(self.preferences)
        }
    }

    /// The saved size, kept within `maxItemsRange` since the plist can be edited by hand.
    private static func savedMaxItems(_ preferences: PluginPreferences) -> Int {
        guard let saved = preferences.int("maxItems") else { return defaultMaxItems }
        return min(max(saved, maxItemsRange.lowerBound), maxItemsRange.upperBound)
    }

    func imageURL(_ file: String) -> URL {
        imageDirectory.appending(path: file)
    }

    /// A clip ready to add: hashed, and an image saved to its file and measured. Making one
    /// reads and writes whole images, so do it off the main actor (see `prepare`).
    struct Prepared: Equatable, Sendable {
        var hash: String
        var content: Entry.Content
    }

    /// Hashes `clip` and, for an image, saves it as `<hash>.png` in `imageDirectory` (unless
    /// it's there already) and reads its size. `nil` when the image can't be saved.
    nonisolated static func prepare(_ clip: Clip, imageDirectory: URL) -> Prepared? {
        let hash = hash(clip)
        switch clip {
        case .text(let text):
            return Prepared(hash: hash, content: .text(text))
        case .image(let png):
            let file = "\(hash).png"
            let url = imageDirectory.appending(path: file)
            do {
                if !FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
                    try png.write(to: url, options: .atomic)
                }
            } catch {
                Log.error("can't save copied image (\(error))", category: "clipboard")
                return nil
            }
            let (width, height) = size(of: png)
            return Prepared(hash: hash, content: .image(file: file, width: width, height: height))
        }
    }

    /// Records `clip` as the newest entry, preparing it here; for text, which is cheap.
    func add(_ clip: Clip, at now: Date = Date()) {
        guard let prepared = Self.prepare(clip, imageDirectory: imageDirectory) else { return }
        add(prepared, at: now)
    }

    /// Records a prepared clip as the newest entry. One already in the history moves to the
    /// top instead of being added again.
    func add(_ prepared: Prepared, at now: Date = Date()) {
        let hash = prepared.hash
        if let index = entries.firstIndex(where: { $0.hash == hash }) {
            var entry = entries.remove(at: index)
            entry.copiedAt = now
            entries.insert(entry, at: 0)
            database.write { db in
                try #sql("UPDATE entries SET copied_at = \(bind: now.timeIntervalSince1970) WHERE id = \(bind: entry.id)")
                    .execute(db)
            }
            return
        }

        // The history may have been cleared, deleting the file, while the image was prepared.
        if case .image(let file, _, _) = prepared.content,
           !FileManager.default.fileExists(atPath: imageURL(file).path) { return }
        let savedID = database.write { db in
            let timestamp = now.timeIntervalSince1970
            switch prepared.content {
            case .text(let text):
                try #sql("""
                    INSERT INTO entries (kind, text, hash, copied_at)
                    VALUES ('text', \(bind: text), \(bind: hash), \(bind: timestamp))
                    """).execute(db)
            case .image(let file, let width, let height):
                try #sql("""
                    INSERT INTO entries (kind, image_file, width, height, hash, copied_at)
                    VALUES ('image', \(bind: file), \(bind: width), \(bind: height), \(bind: hash), \(bind: timestamp))
                    """).execute(db)
            }
            return db.lastInsertedRowID
        }
        let id = savedID ?? nextUnsavedID
        if savedID == nil { nextUnsavedID -= 1 }
        entries.insert(Entry(id: id, content: prepared.content, hash: hash, copiedAt: now), at: 0)
        prune()
    }

    /// Deletes every entry and its image.
    func clear() {
        remove(entries)
    }

    /// Deletes entries beyond `maxItems`, oldest first.
    private func prune() {
        guard entries.count > maxItems else { return }
        remove(Array(entries[maxItems...]))
    }

    private func remove(_ removed: [Entry]) {
        guard !removed.isEmpty else { return }
        let ids = Set(removed.map(\.id))
        entries.removeAll { ids.contains($0.id) }
        let deleted = database.write { db in
            for entry in removed {
                try #sql("DELETE FROM entries WHERE id = \(bind: entry.id)").execute(db)
            }
            return true
        }
        guard deleted == true else { return }
        for case .image(let file, _, _) in removed.map(\.content) {
            try? FileManager.default.removeItem(at: imageURL(file))
        }
    }

    private static func entry(from row: StoredClip) -> Entry? {
        let content: Entry.Content
        switch row.kind {
        case "text":
            guard let text = row.text else { return nil }
            content = .text(text)
        case "image":
            guard let file = row.imageFile else { return nil }
            content = .image(file: file, width: row.width ?? 0, height: row.height ?? 0)
        default:
            return nil
        }
        return Entry(id: row.id, content: content, hash: row.hash, copiedAt: Date(timeIntervalSince1970: row.copiedAt))
    }

    nonisolated private static func hash(_ clip: Clip) -> String {
        let digest = switch clip {
        case .text(let text): SHA256.hash(data: Data(("text:" + text).utf8))
        case .image(let png): SHA256.hash(data: png)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Pixel size of an image, read from its header.
    nonisolated private static func size(of data: Data) -> (Int, Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return (0, 0) }
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
                properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
    }
}
