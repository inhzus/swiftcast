import Foundation
import SwiftCastPluginKit

/// Emoji picker: typing "emoji" offers a row that opens a grid of emoji, the recently used
/// first. Searching matches names and keywords in English and the user's languages; ↩
/// pastes the selected emoji into the app in front (leaving it on the clipboard), ⌘↩ copies.
///
/// The emoji and their names come bundled (see `EmojiData`); what the user picked is kept in
/// its own database, `emoji.db`.
@MainActor
public final class EmojiPlugin: LauncherPlugin {
    public let id = "emoji"
    public let name = "Emoji"
    public let summary = "Type “emoji” to pick one; search in English or your language; ↩ pastes, ⌘↩ copies."
    public let icon = ResultIcon.tile("face.smiling.inverse", .orange)
    public let sectionTitle = "Emoji"
    public let viewTitle: String? = "Emoji"
    public let viewLayout = ViewLayout.grid
    public let resultLimit = 1
    public let permissions = [PermissionNeed(.accessibility, reason: "To paste emoji into the app you’re in")]

    /// Schema of `emoji.db`.
    static let schema = """
        CREATE TABLE IF NOT EXISTS recents (
            emoji TEXT PRIMARY KEY, count INTEGER NOT NULL, used_at REAL NOT NULL);
        """

    let recents: RecentEmojis
    private let languages: [String]
    private let bundle: Bundle?
    private var context: PluginContext?

    private var emojis: [Emoji] = []
    private var search = EmojiSearch([])
    /// Each emoji's row, in `emojis` order.
    private var items: [ResultItem] = []
    private var indexByGlyph: [String: Int] = [:]
    /// Words that open the view besides "Emoji", in the user's languages.
    private let openWords: [String]

    public convenience init() {
        self.init(database: .open("emoji", schema: Self.schema),
                  languages: EmojiData.languages(for: Locale.preferredLanguages))
    }

    /// `bundle` holds the data files; `nil` for the one in the app.
    init(database: Database, languages: [String], bundle: Bundle? = nil) {
        recents = RecentEmojis(database: database)
        self.languages = languages
        self.bundle = bundle
        openWords = languages.compactMap { Self.localTitles[$0] }
    }

    /// "Emoji" in languages that don't spell it so.
    private static let localTitles = [
        "zh": "表情符号", "zh-Hant": "表情符號", "ja": "絵文字", "ko": "이모지", "ru": "Эмодзи",
    ]

    public func activate(_ context: PluginContext) async {
        self.context = context
        guard emojis.isEmpty else { return }
        let languages = languages
        let bundle = bundle ?? EmojiData.bundle
        // Parsing and folding every name takes a moment; keep it off the main thread.
        let (emojis, search) = await Task.detached(priority: .utility) {
            let emojis = EmojiData.load(languages: languages, from: bundle)
            return (emojis, EmojiSearch(emojis))
        }.value
        self.emojis = emojis
        self.search = search
        items = emojis.map(Self.item)
        indexByGlyph = Dictionary(emojis.enumerated().map { ($1.glyph, $0) }, uniquingKeysWith: { first, _ in first })
        Log.info("loaded \(emojis.count) emoji (\(languages.isEmpty ? "English" : "English, " + languages.joined(separator: ", ")))",
                 category: "emoji")
        context.resultsDidChange()
    }

    private static func item(for emoji: Emoji) -> ResultItem {
        let names = emoji.localNames.first.map { [$0, emoji.name] } ?? [emoji.name]
        return ResultItem(
            id: emoji.glyph,
            title: emoji.glyph,
            subtitle: emoji.name,
            icon: .symbol("face.smiling"),
            actions: [ResultAction("Paste", .paste(emoji.glyph)), ResultAction("Copy", .copy(emoji.glyph))],
            previewDetail: names.joined(separator: " · "))
    }

    // MARK: - Results

    /// The row that opens the view, for a query that starts "Emoji" or the word for it in
    /// the user's language.
    public func results(for query: String) -> [ResultItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        let title = "Emoji"
        var best: FuzzyMatcher.Match?
        var bestIsTitle = true
        for (candidate, isTitle) in [(title, true)] + openWords.map({ ($0, false) }) {
            guard let match = FuzzyMatcher.match(query: query, candidate: candidate),
                  match.tier.quality >= .wordPrefix,
                  best.map({ match.tier.quality > $0.tier.quality }) ?? true else { continue }
            best = match
            bestIsTitle = isTitle
        }
        guard let best else { return [] }
        return [ResultItem(
            id: "open",
            title: title,
            highlightedIndices: bestIsTitle ? best.indices : [],
            icon: icon,
            actions: [ResultAction("Open", .openView)],
            match: best.tier.quality)]
    }

    /// With no query, the recently used emoji and then the rest in Unicode's order;
    /// otherwise the emoji whose names or keywords match, best first.
    public func viewResults(for query: String) -> [ResultItem] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            let recent = recents.entries.compactMap { indexByGlyph[$0.glyph] }
            let recentSet = Set(recent)
            return recent.map { items[$0] } + items.indices.filter { !recentSet.contains($0) }.map { items[$0] }
        }
        let counts = Dictionary(recents.entries.map { ($0.glyph, $0.count) }, uniquingKeysWith: max)
        return search.search(query) { [emojis] in counts[emojis[$0].glyph] ?? 0 }.map { items[$0] }
    }

    public func didPerform(_ action: ResultAction, on item: ResultItem) {
        guard indexByGlyph[item.id] != nil else { return }
        recents.record(item.id)
    }

    // MARK: - Settings

    public func settingsSections() -> [SettingsSection] {
        let count = recents.entries.count
        return [
            SettingsSection("Recently Used", rows: [
                SettingsRow(
                    id: "clearRecents",
                    title: "Recently used emoji",
                    detail: "\(count) emoji",
                    control: .button("Clear…", enabled: count > 0, confirmation: SettingsConfirmation(
                        title: "Clear recently used emoji?",
                        message: "The emoji view starts in Unicode’s order again.",
                        action: "Clear",
                        destructive: true))),
            ]),
        ]
    }

    public func performSettingsAction(_ id: String) {
        guard id == "clearRecents" else { return }
        recents.clear()
        context?.resultsDidChange()
    }
}
