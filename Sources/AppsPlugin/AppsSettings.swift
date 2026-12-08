import Foundation
import SwiftCastPluginKit

/// App search preferences, kept in `PluginPreferences` as `apps = { searchFolders = (…); }`.
@MainActor
final class AppsSettings {
    private let preferences: PluginPreferences
    private var observer: DefaultsObserver?

    /// Folders searched for apps on top of `AppIndexer.defaultRoots`.
    var extraFolders: [URL] {
        didSet {
            // Compared by path: a folder from the open panel ends in a slash, a saved one doesn't.
            guard extraFolders.map(\.path) != oldValue.map(\.path) else { return }
            if extraFolders.map(\.path) != savedPaths {
                preferences.set(extraFolders.isEmpty ? nil : extraFolders.map(\.path), forKey: "searchFolders")
            }
            onFoldersChange()
        }
    }

    var onFoldersChange: () -> Void = {}

    private var savedPaths: [String] { preferences.stringArray("searchFolders") ?? [] }

    init(preferences: PluginPreferences) {
        self.preferences = preferences
        extraFolders = (preferences.stringArray("searchFolders") ?? []).map { URL(filePath: $0) }
        // Picks up edits made outside the app; the app's own writes find nothing changed.
        observer = preferences.observe { [weak self] in
            guard let self else { return }
            extraFolders = savedPaths.map { URL(filePath: $0) }
        }
    }
}
