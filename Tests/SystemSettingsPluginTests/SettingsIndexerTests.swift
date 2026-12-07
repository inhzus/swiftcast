import Foundation
import Testing
@testable import SystemSettingsPlugin

/// Builds fake Settings extensions in a temporary folder.
struct ExtensionTree {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCastTests-\(UUID().uuidString)")

    struct Pane {
        var file: String
        var bundleID: String
        var displayName: String
        var extensionPoint = SettingsIndexer.extensionPoint
        var allowsURL = true
        /// Localization → display name, written to `InfoPlist.loctable`.
        var localizedNames: [String: String] = [:]
        /// Localization → anchor → (title, comma-separated keywords).
        var searchTerms: [String: [String: [(String, String)]]] = [:]
        /// Item titles marked `portableOnly` or `desktopOnly`.
        var portableOnly: Set<String> = []
        var desktopOnly: Set<String> = []
    }

    func add(_ pane: Pane) throws {
        let contents = root.appending(path: "\(pane.file).appex/Contents")
        let resources = contents.appending(path: "Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        var settings: [String: Any] = ["allowsXAppleSystemPreferencesURLScheme": pane.allowsURL]
        if !pane.searchTerms.isEmpty { settings["searchTermsFileName"] = pane.file }
        try write([
            "CFBundleIdentifier": pane.bundleID,
            "CFBundleDisplayName": pane.displayName,
            "EXAppExtensionAttributes": [
                "EXExtensionPointIdentifier": pane.extensionPoint,
                "SettingsExtensionAttributes": settings,
            ],
        ], to: contents.appending(path: "Info.plist"))
        if !pane.localizedNames.isEmpty {
            try write(pane.localizedNames.mapValues { ["CFBundleDisplayName": $0] },
                      to: resources.appending(path: "InfoPlist.loctable"))
        }
        for (localization, groups) in pane.searchTerms {
            let lproj = resources.appending(path: "\(localization).lproj")
            try FileManager.default.createDirectory(at: lproj, withIntermediateDirectories: true)
            try write(groups.mapValues { terms in
                ["localizableStrings": terms.map { term -> [String: Any] in
                    var entry: [String: Any] = ["title": term.0, "index": term.1]
                    if pane.portableOnly.contains(term.0) { entry["portableOnly"] = true }
                    if pane.desktopOnly.contains(term.0) { entry["desktopOnly"] = true }
                    return entry
                }]
            }, to: lproj.appending(path: "\(pane.file).searchTerms"))
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ plist: Any, to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
    }
}

struct SettingsIndexerTests {
    @Test func findsPanesThatOpenFromURLs() throws {
        let tree = ExtensionTree()
        defer { tree.remove() }
        try tree.add(.init(file: "Keyboard", bundleID: "com.apple.Keyboard-Settings.extension", displayName: "Keyboard"))
        try tree.add(.init(file: "Bluetooth", bundleID: "com.apple.BluetoothSettings", displayName: "Bluetooth"))
        try tree.add(.init(file: "Widget", bundleID: "com.apple.widget", displayName: "Widget",
                           extensionPoint: "com.apple.widgetkit-extension"))
        try tree.add(.init(file: "Home", bundleID: "com.apple.Home.Privacy", displayName: "Home", allowsURL: false))
        try tree.add(.init(file: "Coverage", bundleID: "com.apple.Coverage-Settings.extension", displayName: "Coverage"))

        let entries = SettingsIndexer(root: tree.root, preferredLanguages: ["en"]).scan()
        #expect(entries.map(\.title) == ["Bluetooth", "Keyboard"])
        #expect(entries.allSatisfy { $0.isPane })
        #expect(entries[1].url.absoluteString == "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
        #expect(entries[1].iconPath.hasSuffix("/Keyboard.appex"))
    }

    @Test func namesPanesInThePreferredLanguage() throws {
        let tree = ExtensionTree()
        defer { tree.remove() }
        try tree.add(.init(file: "Keyboard", bundleID: "kb", displayName: "KeyboardSettings",
                           localizedNames: ["en": "Keyboard", "zh_CN": "键盘"]))

        let chinese = SettingsIndexer(root: tree.root, preferredLanguages: ["zh-Hans-CN"]).scan()
        #expect(chinese[0].title == "键盘")
        #expect(chinese[0].keywords == ["Keyboard", "KeyboardSettings"])

        let english = SettingsIndexer(root: tree.root, preferredLanguages: ["en-US"]).scan()
        #expect(english[0].title == "Keyboard")
        #expect(english[0].keywords == ["KeyboardSettings"])
    }

    @Test func readsItemsFromSearchTerms() throws {
        let tree = ExtensionTree()
        defer { tree.remove() }
        try tree.add(.init(file: "LoginItems", bundleID: "com.apple.LoginItems-Settings.extension",
                           displayName: "LoginItems", localizedNames: ["en": "Login Items"], searchTerms: [
            "en": [
                "startupItemsPref": [("Open at Login", "startup, launch"), ("App Background Activity", "")],
                "ExtensionItems": [("Extensions", "plugins"), ("Login Items", "login, startup apps")],
                "other": [("Extensions", "duplicate")],
            ],
            "zh_CN": ["startupItemsPref": [("登录时打开", "启动")]],
        ]))

        let entries = SettingsIndexer(root: tree.root, preferredLanguages: ["en"]).scan()
        let pane = entries[0]
        #expect(pane.title == "Login Items")
        // The item named like the pane lends its keywords to the pane.
        #expect(pane.keywords == ["LoginItems", "login", "startup apps"])

        let items = Array(entries.dropFirst())
        // By anchor, then in file order; the second "Extensions" is dropped.
        #expect(items.map(\.title) == ["Extensions", "Open at Login", "App Background Activity"])
        #expect(items.allSatisfy { $0.paneTitle == "Login Items" && $0.paneURL == pane.url })
        let openAtLogin = try #require(items.first { $0.title == "Open at Login" })
        #expect(openAtLogin.keywords == ["startup", "launch"])
        #expect(openAtLogin.url.absoluteString
            == "x-apple.systempreferences:com.apple.LoginItems-Settings.extension?startupItemsPref")
        #expect(openAtLogin.id == "com.apple.LoginItems-Settings.extension#startupItemsPref#Open at Login")

        let chinese = SettingsIndexer(root: tree.root, preferredLanguages: ["zh-Hans"]).scan()
        #expect(chinese.dropFirst().map(\.title) == ["登录时打开"])
    }

    @Test func keepsItemsForThisKindOfMac() throws {
        let tree = ExtensionTree()
        defer { tree.remove() }
        try tree.add(.init(file: "Power", bundleID: "com.apple.Battery-Settings.extension", displayName: "PowerPreferences",
                           searchTerms: ["en": ["main": [("Battery Health", ""), ("UPS", ""), ("Power Nap", "")]]],
                           portableOnly: ["Battery Health"], desktopOnly: ["UPS"]))

        let laptop = SettingsIndexer(root: tree.root, preferredLanguages: ["en"], isPortable: true).scan()
        #expect(laptop.map(\.title) == ["Battery", "Battery Health", "Power Nap"])
        let desktop = SettingsIndexer(root: tree.root, preferredLanguages: ["en"], isPortable: false).scan()
        #expect(desktop.map(\.title) == ["Battery", "UPS", "Power Nap"])
    }

    @Test func readsTheInstalledSystemSettings() throws {
        guard FileManager.default.fileExists(atPath: SettingsIndexer.defaultRoot.path) else { return }
        let entries = SettingsIndexer(preferredLanguages: ["en"]).scan()
        let panes = entries.filter(\.isPane).map(\.title)
        #expect(panes.contains("Keyboard"))
        #expect(panes.contains("Login Items"))
        #expect(panes.contains("Battery"))
        #expect(entries.contains { $0.title == "Function Keys" && $0.paneTitle == "Keyboard" })
        #expect(Set(entries.map(\.id)).count == entries.count)
    }
}
