import Foundation

/// A feature of the launcher, such as app search or quick math.
///
/// This is the whole contract between the app and a feature. A plugin is a module that
/// depends only on this one; the app lists plugins in `PluginRegistry` and knows nothing else
/// about them. Plugins describe their rows and what ↩/⌘↩ do as values (`ResultItem`,
/// `Effect`); the app draws the rows and carries out the effects.
///
/// The user can turn a plugin off in Settings. A disabled plugin isn't asked for results and
/// isn't told about the panel; one that starts disabled is activated when first enabled.
@MainActor
public protocol LauncherPlugin: AnyObject {
    /// Stable and unique among plugins, e.g. "apps".
    var id: String { get }
    /// Shown in Settings, e.g. "Applications".
    var name: String { get }
    /// One line saying what the plugin does, shown in Settings.
    var summary: String { get }
    /// Shown next to `name` in Settings.
    var icon: ResultIcon { get }
    /// Heading above the selected row, e.g. "Applications".
    var sectionTitle: String { get }
    /// Most rows `results(for:)` returns; the app sizes its row pool from these.
    var resultLimit: Int { get }
    /// Heading and search placeholder of the plugin's own view (see `Effect.openView`), e.g.
    /// "Clipboard History". `nil` when it has no view.
    var viewTitle: String? { get }
    /// How the plugin's view draws its rows: a list (the default) or a grid of glyphs.
    var viewLayout: ViewLayout { get }
    /// Heading of the plugin's subview `viewID` (see `Effect.openSubview`), e.g.
    /// "Create Snippet". By default, `viewTitle`.
    func viewTitle(for viewID: String) -> String?
    /// How the subview `viewID` draws: a list, a grid or a form. By default, `viewLayout`.
    func viewLayout(for viewID: String) -> ViewLayout
    /// Rows of the list or grid subview `viewID` for `query`. By default, `viewResults(for:)`.
    func viewResults(for query: String, in viewID: String) -> [ResultItem]
    /// What the plugin's view (`viewID` `nil`) or subview `viewID` says when it has no rows,
    /// e.g. "Couldn’t load snippets" when its storage failed. By default `nil`, for the app's
    /// own "Nothing here yet".
    func emptyViewMessage(for viewID: String?) -> String?
    /// The user submitted the form subview `viewID` (⌘↩) with `values`, by field ID, every
    /// required field filled in. `.done` closes the form; `.invalid` keeps it open and shows
    /// the message.
    func submitForm(viewID: String, values: [String: String]) -> FormOutcome
    /// Global shortcut that opens the plugin's view, until the user changes it in Settings.
    /// `nil` for none.
    var defaultViewShortcut: Shortcut? { get }
    /// Whether the app counts each row's daily use, with its title and icon, for the
    /// Statistics page; every plugin's total use is counted either way. Leave it off when
    /// rows hold what the user typed or copied, since their titles would be stored.
    var tracksItemStatistics: Bool { get }

    /// Called once, at launch or when the plugin is first enabled. Loads whatever the plugin
    /// needs (an index, say); at launch the app prewarms the panel after every enabled plugin
    /// has activated.
    func activate(_ context: PluginContext) async
    /// Rows for `query`, best first, at most `resultLimit`. Runs on every keystroke, on the
    /// main actor, so it must be fast. The app ranks every plugin's rows together: by `match`,
    /// then by how much the user picks each row, then registry order and the plugin's own.
    func results(for query: String) -> [ResultItem]
    /// Rows of the plugin's own view for `query`, best first, drawn as a list with the selected
    /// row's `preview` beside it. Like `results(for:)`, runs on every keystroke.
    func viewResults(for query: String) -> [ResultItem]
    /// The grey line below the preview of `item`, the selected row of the plugin's view. Asked
    /// only for the selected row, so it suits text that's costly to work out for every row
    /// (such as how long ago something happened). By default, the row's `previewDetail`.
    func previewDetail(for item: ResultItem) -> String?
    /// Called when the user turns the plugin off; it should stop any background work. It's
    /// activated again if turned back on.
    func deactivate()
    /// Called just after the panel appears.
    func panelDidShow()
    /// Called after the app carried out `action` of `item`, one of this plugin's rows.
    func didPerform(_ action: ResultAction, on item: ResultItem)
    /// Called instead of `didPerform(_:on:)` after the app carried out `action`, the
    /// destructive action of `item` (see `ResultAction.isDestructive`). Returns a short message
    /// the app shows the user when it didn't work, e.g. "Couldn’t delete the snippet", or `nil`.
    /// By default, calls `didPerform(_:on:)` and returns `nil`.
    func didPerformDestructive(_ action: ResultAction, on item: ResultItem) -> String?
    /// File paths of icons the plugin's rows show, rendered ahead of time.
    func iconPaths() -> [String]
    /// The plugin's page in Settings, below the switch that turns it on and off, which the
    /// app draws (see `SettingsSection`). Empty when it has no settings.
    func settingsSections() -> [SettingsSection]
    /// The user changed the row `id` to `value`. The app then asks for the sections again.
    func setSetting(_ id: String, to value: SettingsValue)
    /// The user pressed the button row `id`. The app then asks for the sections again.
    func performSettingsAction(_ id: String)
    /// macOS permissions the plugin needs; the app shows them on Settings → General.
    var permissions: [PermissionNeed] { get }
}

public extension LauncherPlugin {
    var viewTitle: String? { nil }
    var viewLayout: ViewLayout { .list }
    func viewTitle(for viewID: String) -> String? { viewTitle }
    func viewLayout(for viewID: String) -> ViewLayout { viewLayout }
    func viewResults(for query: String, in viewID: String) -> [ResultItem] { viewResults(for: query) }
    func emptyViewMessage(for viewID: String?) -> String? { nil }
    func submitForm(viewID: String, values: [String: String]) -> FormOutcome {
        .invalid(fieldID: nil, message: "Can't save this form")
    }
    var defaultViewShortcut: Shortcut? { nil }
    var tracksItemStatistics: Bool { false }
    func activate(_ context: PluginContext) async {}
    func viewResults(for query: String) -> [ResultItem] { [] }
    func previewDetail(for item: ResultItem) -> String? { item.previewDetail }
    func deactivate() {}
    func panelDidShow() {}
    func didPerform(_ action: ResultAction, on item: ResultItem) {}
    func didPerformDestructive(_ action: ResultAction, on item: ResultItem) -> String? {
        didPerform(action, on: item)
        return nil
    }
    func iconPaths() -> [String] { [] }
    func settingsSections() -> [SettingsSection] { [] }
    func setSetting(_ id: String, to value: SettingsValue) {}
    func performSettingsAction(_ id: String) {}
    var permissions: [PermissionNeed] { [] }
}

/// How a plugin's view draws its rows.
public enum ViewLayout: Equatable, Sendable {
    /// One row per item, beside the selected row's `preview` when rows have one; ↑/↓ move.
    case list
    /// A grid of cells, each drawing the row's `title` large (a glyph, such as an emoji); the
    /// arrow keys move across it. The selected row's `previewDetail(for:)` is shown below the
    /// grid instead of a preview.
    case grid
    /// Fields to fill in, in order, instead of rows (only for a subview, see
    /// `Effect.openSubview`). Tab and ⇧Tab move between fields, ⌘↩ submits them to
    /// `submitForm(viewID:values:)`, and Esc goes back, discarding what was typed.
    case form([FormField])
}

/// One field of a form subview (`ViewLayout.form`).
public struct FormField: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// One line of text; ↩ moves to the next field.
        case line
        /// Several lines; ↩ starts a new line.
        case multiline
    }

    /// The key of the field's value in `submitForm(viewID:values:)`.
    public var id: String
    public var label: String
    /// Grey text in the empty field.
    public var placeholder: String
    public var kind: Kind
    /// The app won't submit the form while this field is blank.
    public var isRequired: Bool

    public init(id: String, label: String, placeholder: String = "", kind: Kind = .line, isRequired: Bool = false) {
        self.id = id
        self.label = label
        self.placeholder = placeholder
        self.kind = kind
        self.isRequired = isRequired
    }
}

/// What came of submitting a form.
public enum FormOutcome: Equatable, Sendable {
    /// Saved: the form closes to the plugin's view, which shows `message` (e.g. "Snippet
    /// saved") until the user moves on.
    case done(message: String?)
    /// Not saved: the form stays open with what was typed, and shows `message` under the
    /// field `fieldID`, or above the fields when `nil`.
    case invalid(fieldID: String?, message: String)
}

/// What the app offers a plugin.
@MainActor
public struct PluginContext {
    /// Tells the app the plugin's results changed without the query changing (an index was
    /// rebuilt, say), so it searches again.
    public let resultsDidChange: () -> Void
    /// Up to 60 points for a row the user picks often and lately, by the row's `id`; zero for
    /// one never picked. For a plugin that ranks many rows itself, so the rows it keeps
    /// within `resultLimit` include the ones the user reaches for.
    public let usageBoost: (String) -> Int
    /// Hands the app usage the plugin recorded itself before the app kept it.
    /// Returns true only when the plugin can safely delete its copy.
    public let importUsage: ([UsageRecord]) -> Bool

    public init(resultsDidChange: @escaping () -> Void = {},
                usageBoost: @escaping (String) -> Int = { _ in 0 },
                importUsage: @escaping ([UsageRecord]) -> Bool = { _ in false }) {
        self.resultsDidChange = resultsDidChange
        self.usageBoost = usageBoost
        self.importUsage = importUsage
    }
}

/// How often and how recently the user picked one of a plugin's rows.
public struct UsageRecord: Equatable, Sendable {
    public var id: String
    public var count: Int
    public var lastUsed: Date

    public init(id: String, count: Int, lastUsed: Date) {
        self.id = id
        self.count = count
        self.lastUsed = lastUsed
    }
}

/// How well a row matched the query, compared across plugins. Strongest last.
public enum MatchQuality: Int, Comparable, Sendable {
    /// The query's letters appear in order, with gaps.
    case fuzzy
    case substring
    /// A word inside the title starts with the query.
    case wordPrefix
    /// The query spells the title's word initials.
    case initials
    case prefix
    case exact

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One row in the launcher.
public struct ResultItem: Hashable, Sendable {
    /// Unique among the plugin's rows, and stable across queries so a selection can survive
    /// a refresh.
    public var id: String
    public var title: String
    /// Character offsets into `title` drawn in bold, such as the letters a query matched.
    public var highlightedIndices: [Int]
    /// Grey text after the title.
    public var detail: String?
    /// Grey text on a second line below the title.
    public var subtitle: String?
    public var icon: ResultIcon
    /// The first runs on ↩ and the second on ⌘↩, and one marked `isDestructive` on ⌃⌫ ⌃⌫;
    /// the key hints show their titles.
    public var actions: [ResultAction]
    /// How well the row matched; the app ranks rows from every plugin by it. Unused in a
    /// plugin's view.
    public var match: MatchQuality
    /// Shown beside the list while the row is selected in a plugin's view.
    public var preview: ResultPreview?
    /// Grey text below the preview, e.g. "142 characters · 3 min ago".
    public var previewDetail: String?

    public init(id: String, title: String, highlightedIndices: [Int] = [], detail: String? = nil,
                subtitle: String? = nil, icon: ResultIcon, actions: [ResultAction], match: MatchQuality = .prefix,
                preview: ResultPreview? = nil, previewDetail: String? = nil) {
        self.id = id
        self.title = title
        self.highlightedIndices = highlightedIndices
        self.detail = detail
        self.subtitle = subtitle
        self.icon = icon
        self.actions = actions
        self.match = match
        self.preview = preview
        self.previewDetail = previewDetail
    }
}

public enum ResultPreview: Hashable, Sendable {
    case text(String)
    /// The image file at this URL.
    case image(URL)
}

public enum ResultIcon: Hashable, Sendable {
    /// The Finder icon of the file at this path.
    case file(String)
    /// An SF Symbol.
    case symbol(String)
    /// An SF Symbol in white on a rounded square of a color, in the shape and size of an app
    /// icon, for a plugin's own row that sits among apps.
    case tile(String, Tint)

    /// A system color, which the app adjusts for light and dark mode.
    public enum Tint: Hashable, Sendable {
        case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, gray
    }
}

public struct ResultAction: Hashable, Sendable {
    /// Shown in the key hints, e.g. "Open".
    public var title: String
    public var effect: Effect
    /// The panel stays open after the action runs and the rows refresh, for actions the user
    /// repeats, such as toggling several items.
    public var keepsPanelOpen: Bool
    /// Runs on ⌃⌫ instead of ↩ or ⌘↩, and only once the user presses ⌃⌫ a second time on the
    /// same row; the panel stays open and the rows refresh. For deleting what the row shows.
    /// Put it after the row's ↩ and ⌘↩ actions. It isn't counted as a use of the row.
    public var isDestructive: Bool

    public init(_ title: String, _ effect: Effect, keepsPanelOpen: Bool = false, isDestructive: Bool = false) {
        self.title = title
        self.effect = effect
        self.keepsPanelOpen = keepsPanelOpen
        self.isDestructive = isDestructive
    }
}

/// Something the app does when an action runs. The panel closes first, except for `openView`
/// and `openSubview`.
public enum Effect: Hashable, Sendable {
    case openApplication(URL)
    /// Opens a file or URL in its default app.
    case open(URL)
    case revealInFinder(URL)
    case copy(String)
    /// Copies the PNG image file at this URL.
    case copyImage(URL)
    /// Copies `text`, then pastes it into the app in front (⌘V). Needs Accessibility access;
    /// without it, only copies.
    case paste(String)
    /// Copies the PNG image file at this URL, then pastes it like `paste`.
    case pasteImage(URL)
    /// Shows the plugin's own view (`viewResults(for:)`) in the panel, with an empty search.
    /// Esc goes back.
    case openView
    /// Shows the plugin's subview `id` in the panel (see `viewTitle(for:)`,
    /// `viewLayout(for:)`), such as a form. Esc goes back to where it was opened from: the
    /// plugin's view or the search. View shortcuts open only the plugin's own view.
    case openSubview(id: String)
    /// Nothing for the app to do beyond closing the panel: the plugin carries out the action
    /// itself in `didPerform(_:on:)`, telling its actions apart by this ID.
    case custom(String)
}
