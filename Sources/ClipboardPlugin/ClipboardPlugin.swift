import Foundation
import SwiftCastPluginKit

/// Clipboard history: keeps the text and images the user copies. Typing "clip" offers a row
/// that opens the history, where ↩ pastes an entry into the app in front and ⌘↩ copies it.
///
/// Keeps the history in its own database, `clipboard.db`, with images as PNG files beside it,
/// and its history size in the app's preferences.
@MainActor
public final class ClipboardPlugin: LauncherPlugin {
    public let id = "clipboard"
    public let name = "Clipboard History"
    public let summary = "Keeps the text and images you copy; type “clip” to browse them; ↩ pastes, ⌘↩ copies."
    public let icon = ResultIcon.tile("list.clipboard.fill", .blue)
    public let sectionTitle = "Clipboard"
    public let viewTitle: String? = "Clipboard History"
    /// ⌃⌥⇧⌘C.
    public let defaultViewShortcut: Shortcut? = Shortcut(
        keyCode: 8, modifiers: Shortcut.control | Shortcut.option | Shortcut.shift | Shortcut.command)
    public let resultLimit = 1
    public let permissions = [PermissionNeed(.accessibility, reason: "To paste entries into the app you’re in")]

    /// Longest row title; the preview shows the rest.
    static let titleLength = 120

    /// Schema of `clipboard.db`.
    static let schema = """
        CREATE TABLE IF NOT EXISTS entries (
            id INTEGER PRIMARY KEY, kind TEXT NOT NULL, text TEXT, image_file TEXT,
            width INTEGER, height INTEGER, hash TEXT NOT NULL UNIQUE, copied_at REAL NOT NULL);
        DROP TABLE IF EXISTS settings;
        """

    let store: ClipboardStore
    private let monitor = ClipboardMonitor()
    private var context: PluginContext?
    private let relativeTime = RelativeDateTimeFormatter()

    public convenience init() {
        self.init(
            database: .open("clipboard", schema: Self.schema),
            preferences: PluginPreferences(pluginID: "clipboard"),
            imageDirectory: Database.directory.appending(path: "clipboard"))
    }

    init(database: Database, preferences: PluginPreferences, imageDirectory: URL) {
        store = ClipboardStore(database: database, preferences: preferences, imageDirectory: imageDirectory)
        monitor.onCopy = { [weak self] content in self?.record(content) }
    }

    public func activate(_ context: PluginContext) async {
        self.context = context
        monitor.start()
        Log.info("watching the pasteboard; \(store.entries.count) entries kept", category: "clipboard")
    }

    public func deactivate() {
        monitor.stop()
        Log.info("stopped watching the pasteboard", category: "clipboard")
    }

    // MARK: - Results

    /// The row that opens the history, for a query that starts "Clipboard History", one of its
    /// words, or spells its initials.
    public func results(for query: String) -> [ResultItem] {
        let title = "Clipboard History"
        guard let match = FuzzyMatcher.match(query: query, candidate: title),
              match.tier.quality >= .wordPrefix else { return [] }
        return [ResultItem(
            id: "history",
            title: title,
            highlightedIndices: match.indices,
            detail: itemCount,
            icon: icon,
            actions: [ResultAction("Open", .openView)],
            match: match.tier.quality
        )]
    }

    /// Entries newest first; text ones whose text contains `query`, and images for an empty
    /// query or one "image" starts with.
    ///
    /// Runs on every keystroke over the whole history, so each entry's row and search text
    /// are made once and kept (an entry's content never changes), and the age, which changes,
    /// is left to `previewDetail(for:)`.
    public func viewResults(for query: String) -> [ResultItem] {
        let query = Self.folded(query.trimmingCharacters(in: .whitespaces))
        let matchesImages = query.isEmpty || "image".hasPrefix(query)
        let rows = store.entries.compactMap { entry -> ResultItem? in
            let cached = cached(entry)
            if let searchText = cached.searchText {
                guard query.isEmpty || searchText.range(of: query, options: .literal).location != NSNotFound
                else { return nil }
            } else {
                guard matchesImages else { return nil }
            }
            return cached.item
        }
        // Drop deleted entries now and then, rather than tracking every deletion.
        if cache.count > store.entries.count + 100 {
            let ids = Set(store.entries.map(\.id))
            cache = cache.filter { ids.contains($0.key) }
        }
        return rows
    }

    /// `text` with case and diacritics removed, so a literal search of it matches regardless.
    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// "142 characters · Copied 3 minutes ago", for the selected row only: formatting the age
    /// of every entry on every keystroke costs more than all the other work.
    public func previewDetail(for item: ResultItem) -> String? {
        guard let id = Int64(item.id), let entry = store.entries.first(where: { $0.id == id }) else { return nil }
        let age = relativeTime.localizedString(for: entry.copiedAt, relativeTo: Date())
        switch entry.content {
        case .text(let text):
            let count = characterCount(of: text, entry: entry)
            return "\(count) character\(count == 1 ? "" : "s") · Copied \(age)"
        case .image(_, let width, let height):
            return "\(width)×\(height) · Copied \(age)"
        }
    }

    /// An entry's row and, for text, its folded text to search.
    private struct Cached {
        /// The entry's hash: IDs are reused once the history is cleared.
        var hash: String
        var item: ResultItem
        var searchText: NSString?
        /// The text's length in characters, counted the first time the entry is selected:
        /// counting a long text takes a while (44 ms for 7 MB of CJK).
        var characterCount: Int?
    }

    /// `text.count`, kept with the entry's cached row once counted.
    private func characterCount(of text: String, entry: ClipboardStore.Entry) -> Int {
        guard var cached = cache[entry.id], cached.hash == entry.hash else { return text.count }
        if let count = cached.characterCount { return count }
        let count = text.count
        cached.characterCount = count
        cache[entry.id] = cached
        return count
    }

    /// Entries' rows already made, by entry ID.
    private var cache: [Int64: Cached] = [:]

    private func cached(_ entry: ClipboardStore.Entry) -> Cached {
        if let cached = cache[entry.id], cached.hash == entry.hash { return cached }
        let searchText: NSString? = if case .text(let text) = entry.content { Self.folded(text) as NSString } else { nil }
        let cached = Cached(hash: entry.hash, item: item(for: entry), searchText: searchText)
        cache[entry.id] = cached
        return cached
    }

    func item(for entry: ClipboardStore.Entry) -> ResultItem {
        let item: ResultItem
        switch entry.content {
        case .text(let text):
            item = ResultItem(
                id: String(entry.id),
                title: Self.title(for: text),
                icon: .tile("doc.text.fill", .blue),
                actions: [ResultAction("Paste", .paste(text)), ResultAction("Copy", .copy(text))],
                preview: .text(text))
        case .image(let file, let width, let height):
            let url = store.imageURL(file)
            item = ResultItem(
                id: String(entry.id),
                title: "Image \(width)×\(height)",
                icon: .tile("photo.fill", .pink),
                actions: [ResultAction("Paste", .pasteImage(url)), ResultAction("Copy", .copyImage(url))],
                preview: .image(url))
        }
        return item
    }

    /// The first line with text, trimmed and cut to `titleLength`.
    static func title(for text: String) -> String {
        // Scans line by line rather than splitting all of a long text.
        var line = ""
        var rest = text[...]
        while line.isEmpty && !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            line = rest[..<end].trimmingCharacters(in: .whitespaces)
            rest = end == rest.endIndex ? rest[end...] : rest[rest.index(after: end)...]
        }
        return line.count > titleLength ? String(line.prefix(titleLength)) + "…" : line
    }

    private var itemCount: String {
        let count = store.entries.count
        return "\(count) item\(count == 1 ? "" : "s")"
    }

    // MARK: - Recording

    private func record(_ content: ClipboardMonitor.Content) {
        switch content {
        case .text(let text):
            add(.text(text))
        case .image(let data, let type):
            // Converting, hashing and saving an image can take a while for a big one.
            let directory = store.imageDirectory
            Task {
                let prepared = await Task.detached(priority: .utility) {
                    ClipboardMonitor.png(from: data, type: type)
                        .flatMap { ClipboardStore.prepare(.image($0), imageDirectory: directory) }
                }.value
                if let prepared {
                    store.add(prepared)
                    context?.resultsDidChange()
                }
            }
        }
    }

    func add(_ clip: Clip) {
        store.add(clip)
        context?.resultsDidChange()
    }

    // MARK: - Settings

    public func settingsSections() -> [SettingsSection] {
        [
            SettingsSection("History", rows: [
                SettingsRow(
                    id: "maxItems",
                    title: "Keep up to",
                    detail: "Items beyond this are deleted, oldest first.",
                    control: .number(store.maxItems, range: ClipboardStore.maxItemsRange)),
                SettingsRow(
                    id: "clearHistory",
                    title: "Clipboard history",
                    detail: itemCount,
                    control: .button("Clear…", enabled: !store.entries.isEmpty, confirmation: SettingsConfirmation(
                        title: "Clear clipboard history?",
                        message: "Every copied text and image kept so far is deleted.",
                        action: "Clear",
                        destructive: true))),
            ]),
        ]
    }

    public func setSetting(_ id: String, to value: SettingsValue) {
        guard id == "maxItems", case .int(let count) = value else { return }
        let range = ClipboardStore.maxItemsRange
        store.maxItems = min(max(count, range.lowerBound), range.upperBound)
        context?.resultsDidChange()
    }

    public func performSettingsAction(_ id: String) {
        guard id == "clearHistory" else { return }
        store.clear()
        context?.resultsDidChange()
    }
}
