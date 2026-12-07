import Foundation
import IOKit.ps

/// Finds the panes of System Settings, and the items inside them, from the extensions that
/// make up the app. Nothing is hard-coded, so the list follows the installed macOS.
///
/// Each pane is a `.appex` whose `Info.plist` names the Settings extension point. Its
/// `SettingsExtensionAttributes` say whether it opens from an
/// `x-apple.systempreferences:` URL and name its `.searchTerms` file: a localized plist of
/// the pane's items, grouped by the anchor that opens them, each with a title and keywords.
struct SettingsIndexer: Sendable {
    static let defaultRoot = URL(filePath: "/System/Library/ExtensionKit/Extensions")
    static let extensionPoint = "com.apple.Settings.extension.ui"
    static let urlScheme = "x-apple.systempreferences"

    /// Panes System Settings only shows on some Macs (school or managed ones, or with an
    /// AppleCare plan), which open blank elsewhere.
    static let hiddenPanes: Set<String> = [
        "com.apple.ClassKit-Settings.extension",
        "com.apple.Classroom-Settings.extension",
        "com.apple.Coverage-Settings.extension",
        "com.apple.FollowUpSettings.FollowUpSettingsExtension",
    ]

    /// English names of panes that don't carry a localized name of their own.
    static let fallbackNames = [
        "com.apple.Battery-Settings.extension": "Battery",
        "com.apple.HeadphoneSettings": "Headphones",
    ]

    var root: URL
    var preferredLanguages: [String]
    /// Whether this Mac runs on a battery; some items show only on laptops or only on desktops.
    var isPortable: Bool

    init(root: URL = SettingsIndexer.defaultRoot, preferredLanguages: [String] = Locale.preferredLanguages,
         isPortable: Bool = SettingsIndexer.hasInternalBattery()) {
        self.root = root
        self.preferredLanguages = preferredLanguages
        self.isPortable = isPortable
    }

    /// Every pane sorted by title, each followed by its items.
    func scan() -> [SettingsEntry] {
        let bundles = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return bundles
            .filter { $0.pathExtension == "appex" }
            .compactMap(entries(forExtensionAt:))
            .sorted { $0[0].title.localizedStandardCompare($1[0].title) == .orderedAscending }
            .flatMap { $0 }
    }

    /// The pane at `url` followed by its items, or `nil` when it isn't a Settings pane that
    /// opens from a URL.
    func entries(forExtensionAt url: URL) -> [SettingsEntry]? {
        let resources = url.appending(path: "Contents/Resources")
        guard let info = Self.plist(at: url.appending(path: "Contents/Info.plist")),
              let bundleID = info["CFBundleIdentifier"] as? String,
              !Self.hiddenPanes.contains(bundleID),
              let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
              attributes["EXExtensionPointIdentifier"] as? String == Self.extensionPoint,
              let settings = attributes["SettingsExtensionAttributes"] as? [String: Any],
              settings["allowsXAppleSystemPreferencesURLScheme"] as? Bool == true,
              let paneURL = Self.url(bundleID: bundleID, anchor: nil)
        else { return nil }

        let loctable = Self.plist(at: resources.appending(path: "InfoPlist.loctable"))
        let english = Self.localizedName(resources: resources, loctable: loctable, preferredLanguages: ["en"])
        let fallback = Self.fallbackNames[bundleID]
            ?? Self.nonEmpty(info["CFBundleDisplayName"]) ?? Self.nonEmpty(info["CFBundleName"])
            ?? url.deletingPathExtension().lastPathComponent
        let title = Self.localizedName(resources: resources, loctable: loctable, preferredLanguages: preferredLanguages)
            ?? english ?? fallback
        let iconPath = url.path

        var paneKeywords = [english, fallback].compactMap { $0 }
        var items: [SettingsEntry] = []
        var seenTitles: Set<String> = [title.lowercased()]
        if let fileName = settings["searchTermsFileName"] as? String {
            for (anchor, terms) in searchTerms(named: fileName, resources: resources) {
                guard let itemURL = Self.url(bundleID: bundleID, anchor: anchor) else { continue }
                for term in terms {
                    // An item named like its pane describes the pane itself.
                    guard seenTitles.insert(term.title.lowercased()).inserted else {
                        if term.title.caseInsensitiveCompare(title) == .orderedSame {
                            paneKeywords += term.keywords
                        }
                        continue
                    }
                    items.append(SettingsEntry(
                        id: "\(bundleID)#\(anchor)#\(term.title)", title: term.title, keywords: term.keywords,
                        paneTitle: title, url: itemURL, paneURL: paneURL, iconPath: iconPath))
                }
            }
        }

        let pane = SettingsEntry(id: bundleID, title: title, keywords: paneKeywords, url: paneURL, iconPath: iconPath)
        return [pane] + items
    }

    /// One item of a `.searchTerms` file.
    struct Term: Equatable {
        var title: String
        var keywords: [String]
    }

    /// The items of the pane's `<name>.searchTerms` in the first of `preferredLanguages` it's
    /// translated into, by anchor, sorted by anchor so the order is stable.
    func searchTerms(named name: String, resources: URL) -> [(anchor: String, terms: [Term])] {
        let file = "\(name).searchTerms"
        let available = Self.localizations(in: resources).filter {
            FileManager.default.fileExists(atPath: resources.appending(path: "\($0).lproj/\(file)").path)
        }
        let localization = Bundle.preferredLocalizations(from: available, forPreferences: preferredLanguages).first
            ?? (available.contains("en") ? "en" : available.first)
        guard let localization,
              let groups = Self.plist(at: resources.appending(path: "\(localization).lproj/\(file)"))
        else { return [] }

        return groups.keys.sorted().compactMap { anchor in
            let strings = (groups[anchor] as? [String: Any])?["localizableStrings"] as? [[String: Any]] ?? []
            let terms = strings.compactMap { entry -> Term? in
                guard let title = Self.nonEmpty(entry["title"]),
                      entry["portableOnly"] as? Bool != true || isPortable,
                      entry["desktopOnly"] as? Bool != true || !isPortable
                else { return nil }
                let keywords = (entry["index"] as? String ?? "").split(separator: ",").map(String.init)
                return Term(title: title, keywords: keywords)
            }
            return terms.isEmpty ? nil : (anchor, terms)
        }
    }

    /// `x-apple.systempreferences:<bundle ID>`, with `?<anchor>` to open a section of the pane.
    static func url(bundleID: String, anchor: String?) -> URL? {
        var string = "\(urlScheme):\(bundleID)"
        if let anchor {
            guard let encoded = anchor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
            string += "?\(encoded)"
        }
        return URL(string: string)
    }

    /// Whether one of the Mac's power sources is an internal battery.
    static func hasInternalBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }

    // MARK: - Localization

    /// The pane's name in the first of `preferredLanguages` it's translated into, read from its
    /// `InfoPlist.strings` or its `InfoPlist.loctable`, passed in parsed. Like
    /// `AppIndexer.localizedName` in AppsPlugin, which a plugin can't import.
    static func localizedName(resources: URL, loctable: [String: Any]?, preferredLanguages: [String]) -> String? {
        let available = Array(Set(localizations(in: resources) + (loctable?.keys.filter { $0 != "LocProvenance" } ?? [])))
        guard let localization = Bundle.preferredLocalizations(from: available, forPreferences: preferredLanguages).first
        else { return nil }
        let strings = plist(at: resources.appending(path: "\(localization).lproj/InfoPlist.strings"))
            ?? loctable?[localization] as? [String: Any]
        return nonEmpty(strings?["CFBundleDisplayName"]) ?? nonEmpty(strings?["CFBundleName"])
    }

    /// The names of the `.lproj` folders in `resources`, such as "en" or "zh_CN".
    static func localizations(in resources: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: resources.path)) ?? []
        return names.filter { $0.hasSuffix(".lproj") }.map { String($0.dropLast(6)) }
    }

    static func plist(at url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url))
            .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        return text
    }
}
