import Foundation

/// A place in System Settings that can be searched and opened: a pane, such as Keyboard, or
/// an item inside one, such as Keyboard's Function Keys.
struct SettingsEntry: Hashable, Identifiable, Sendable {
    /// The pane's bundle ID, or for an item the bundle ID, its group and its title.
    let id: String
    let title: String
    /// Other words that find the entry, matched with a penalty (e.g. "fn", "F1" for Function
    /// Keys). Never contains `title`.
    let keywords: [String]
    /// The title of the pane an item belongs to; `nil` for a pane.
    let paneTitle: String?
    /// Opens the entry in System Settings.
    let url: URL
    /// Opens the entry's pane; `url` for a pane.
    let paneURL: URL
    /// The pane's extension bundle, whose Finder icon is the pane's icon.
    let iconPath: String

    var isPane: Bool { paneTitle == nil }

    init(id: String, title: String, keywords: [String] = [], paneTitle: String? = nil, url: URL, paneURL: URL? = nil,
         iconPath: String) {
        self.id = id
        self.title = title
        self.paneTitle = paneTitle
        self.url = url
        self.paneURL = paneURL ?? url
        self.iconPath = iconPath
        var seen: Set<String> = [title.lowercased()]
        self.keywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}
