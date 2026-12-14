import Foundation
import SwiftCastPluginKit

/// Snippets: text the user saves to paste again. Typing "snip" offers rows that open the
/// snippets (↩ pastes one into the app in front, ⌘↩ copies it, ⌃⌫ twice deletes it) and a
/// form that creates one. Typing a snippet's keyword alone offers that snippet first.
///
/// Keeps the snippets in its own database, `snippets.db`. Snippets hold what the user typed,
/// so they're never logged and their rows aren't counted by name in Statistics.
@MainActor
public final class SnippetPlugin: LauncherPlugin {
    public let id = "snippets"
    public let name = "Snippets"
    public let summary = "Saves text you reuse; type “snip” to search or create snippets, or a snippet’s keyword to paste it; ↩ pastes, ⌘↩ copies."
    public let icon = ResultIcon.tile("text.quote", .orange)
    public let sectionTitle = "Snippets"
    public let viewTitle: String? = "Snippets"
    /// The search and create rows, and a snippet whose keyword was typed.
    public let resultLimit = 3
    public let permissions = [PermissionNeed(.accessibility, reason: "To paste snippets into the app you’re in")]
    // Rows hold the user's own text, so they aren't counted by title.
    public let tracksItemStatistics = false

    /// The subview with the form that creates a snippet.
    static let createViewID = "create"
    /// `Effect.custom` of the action that deletes a snippet in the view.
    static let deleteActionID = "delete"

    enum Field {
        static let title = "title"
        static let content = "content"
        static let keyword = "keyword"
    }

    static let createFields = [
        FormField(id: Field.title, label: "Title", placeholder: "e.g. Home address", isRequired: true),
        FormField(id: Field.content, label: "Content", placeholder: "The text to paste", kind: .multiline,
                  isRequired: true),
        FormField(id: Field.keyword, label: "Keyword",
                  placeholder: "Type it in the search to find this snippet first, e.g. addr"),
    ]

    /// Schema of `snippets.db`. `COLLATE NOCASE` only folds ASCII; the store also checks
    /// keywords against each other, ignoring case in every script, before saving.
    /// `AUTOINCREMENT` so a deleted snippet's ID never comes back: the app keeps how often
    /// rows are picked by ID, which a new snippet mustn't inherit.
    nonisolated static let schema = """
        CREATE TABLE IF NOT EXISTS snippets (
            id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, content TEXT NOT NULL,
            keyword TEXT UNIQUE COLLATE NOCASE, created_at REAL NOT NULL, updated_at REAL NOT NULL);
        """

    /// Brings `snippets.db` files from earlier versions up to `schema` (see `LegacySnippets`).
    nonisolated static let migrations = [
        Database.Migration("snippetsAddTimestamps") { try LegacySnippets.upgrade($0) },
    ]

    let store: SnippetStore
    /// Each snippet's content folded for search, by ID; snippets never change once saved.
    private var searchTexts: [Int64: NSString] = [:]

    public convenience init() {
        self.init(database: .open("snippets", schema: Self.schema, migrations: Self.migrations))
    }

    init(database: Database) {
        store = SnippetStore(database: database)
    }

    public func activate(_ context: PluginContext) async {
        if store.isAvailable {
            Log.info("\(store.snippets.count) snippets kept", category: "snippets")
        } else {
            Log.error("can't read the snippets; saving and deleting are off", category: "snippets")
        }
    }

    // MARK: - Search

    /// A snippet whose keyword is the query, and the rows that open the snippets and the
    /// form, for a query that starts their titles, one of their words, or spells their
    /// initials.
    public func results(for query: String) -> [ResultItem] {
        var rows: [ResultItem] = []
        if let snippet = store.snippet(withKeyword: query) {
            rows.append(ResultItem(
                id: "keyword:\(snippet.id)",
                title: snippet.title,
                subtitle: snippet.keyword,
                icon: .tile("doc.text.fill", .orange),
                actions: Self.actions(for: snippet, deletable: false),
                match: .exact))
        }
        let openers: [(id: String, title: String, action: ResultAction, icon: ResultIcon, detail: String?)] = [
            ("search", "Search Snippets", ResultAction("Open", .openView), icon, itemCount),
            ("create", "Create Snippet", ResultAction("Create", .openSubview(id: Self.createViewID)),
             ResultIcon.tile("square.and.pencil", .orange), nil),
        ]
        for (id, title, action, icon, detail) in openers {
            guard let match = FuzzyMatcher.match(query: query, candidate: title),
                  match.tier.quality >= .wordPrefix else { continue }
            rows.append(ResultItem(
                id: id, title: title, highlightedIndices: match.indices, detail: detail, icon: icon,
                actions: [action], match: match.tier.quality))
        }
        return rows
    }

    /// Snippets for `query`, newest first among equals: one whose keyword is the query, then
    /// titles that match it (best first), then keywords that start with it, then contents
    /// that contain it, ignoring case and diacritics.
    public func viewResults(for query: String) -> [ResultItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return store.snippets.map { item(for: $0) } }
        let keyword = SnippetStore.foldedKeyword(query)
        let folded = Self.folded(query)
        var ranked: [(tier: Int, score: Int, order: Int, item: ResultItem)] = []
        for (order, snippet) in store.snippets.enumerated() {
            let snippetKeyword = snippet.keyword.map(SnippetStore.foldedKeyword)
            if snippetKeyword == keyword {
                ranked.append((0, 0, order, item(for: snippet)))
            } else if let match = FuzzyMatcher.match(query: query, candidate: snippet.title) {
                ranked.append((1, -match.score, order, item(for: snippet, highlighting: match.indices)))
            } else if snippetKeyword?.hasPrefix(keyword) == true {
                ranked.append((2, 0, order, item(for: snippet)))
            } else if searchText(for: snippet).range(of: folded, options: .literal).location != NSNotFound {
                ranked.append((3, 0, order, item(for: snippet)))
            }
        }
        return ranked.sorted { ($0.tier, $0.score, $0.order) < ($1.tier, $1.score, $1.order) }.map(\.item)
    }

    /// "142 characters · Keyword “addr”".
    public func previewDetail(for item: ResultItem) -> String? {
        guard let id = Int64(item.id), let snippet = store.snippets.first(where: { $0.id == id }) else { return nil }
        let count = snippet.content.count
        let characters = "\(count) character\(count == 1 ? "" : "s")"
        return snippet.keyword.map { "\(characters) · Keyword “\($0)”" } ?? characters
    }

    func item(for snippet: Snippet, highlighting indices: [Int] = []) -> ResultItem {
        ResultItem(
            id: String(snippet.id),
            title: snippet.title,
            highlightedIndices: indices,
            subtitle: snippet.keyword,
            icon: .tile("doc.text.fill", .orange),
            actions: Self.actions(for: snippet, deletable: true),
            preview: .text(snippet.content))
    }

    private static func actions(for snippet: Snippet, deletable: Bool) -> [ResultAction] {
        var actions = [ResultAction("Paste", .paste(snippet.content)), ResultAction("Copy", .copy(snippet.content))]
        if deletable {
            actions.append(ResultAction("Delete", .custom(deleteActionID), keepsPanelOpen: true, isDestructive: true))
        }
        return actions
    }

    private func searchText(for snippet: Snippet) -> NSString {
        if let text = searchTexts[snippet.id] { return text }
        let text = Self.folded(snippet.content) as NSString
        searchTexts[snippet.id] = text
        return text
    }

    /// `text` with case and diacritics removed, so a literal search of it matches regardless.
    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private var itemCount: String {
        guard store.isAvailable else { return Self.unavailableMessage }
        let count = store.snippets.count
        return "\(count) snippet\(count == 1 ? "" : "s")"
    }

    // MARK: - Create and delete

    public func viewTitle(for viewID: String) -> String? {
        viewID == Self.createViewID ? "Create Snippet" : viewTitle
    }

    public func viewLayout(for viewID: String) -> ViewLayout {
        viewID == Self.createViewID ? .form(Self.createFields) : viewLayout
    }

    /// Says why the view is empty when the snippets couldn't be read; otherwise the app's own.
    public func emptyViewMessage(for viewID: String?) -> String? {
        store.isAvailable ? nil : Self.unavailableMessage
    }

    public func submitForm(viewID: String, values: [String: String]) -> FormOutcome {
        guard viewID == Self.createViewID else { return .invalid(fieldID: nil, message: "Can't save this form") }
        let result = store.add(
            title: values[Field.title] ?? "", content: values[Field.content] ?? "", keyword: values[Field.keyword])
        switch result {
        case .success:
            return .done(message: "Snippet saved")
        case .failure(let error):
            return Self.outcome(for: error)
        }
    }

    static func outcome(for error: SnippetStore.SaveError) -> FormOutcome {
        switch error {
        case .titleMissing: .invalid(fieldID: Field.title, message: "Title is required")
        case .contentMissing: .invalid(fieldID: Field.content, message: "Content is required")
        case .keywordHasSpaces: .invalid(fieldID: Field.keyword, message: "A keyword can’t contain spaces")
        case .keywordTaken: .invalid(fieldID: Field.keyword, message: "Another snippet already uses this keyword")
        case .notSaved: .invalid(fieldID: nil, message: "Couldn’t save the snippet")
        case .unavailable: .invalid(fieldID: nil, message: unavailableMessage)
        }
    }

    static let unavailableMessage = "Couldn’t load snippets"
    static let deleteFailedMessage = "Couldn’t delete the snippet"

    /// Deletes the row's snippet; a message when it's still there.
    public func didPerformDestructive(_ action: ResultAction, on item: ResultItem) -> String? {
        guard action.effect == .custom(Self.deleteActionID), let id = Int64(item.id) else { return nil }
        guard store.isAvailable else { return Self.unavailableMessage }
        // Already gone (a stale row): nothing to report.
        guard store.snippets.contains(where: { $0.id == id }) else { return nil }
        guard store.delete(id: id) else {
            Log.error("can't delete a snippet", category: "snippets")
            return Self.deleteFailedMessage
        }
        searchTexts[id] = nil
        return nil
    }
}
