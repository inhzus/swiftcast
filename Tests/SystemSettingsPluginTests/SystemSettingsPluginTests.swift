import Foundation
import SwiftCastPluginKit
import Testing
@testable import SystemSettingsPlugin

@MainActor
struct SystemSettingsPluginTests {
    private static let keyboardURL = URL(string: "x-apple.systempreferences:kb")!

    private static func pane(_ title: String, keywords: [String] = []) -> SettingsEntry {
        SettingsEntry(id: title, title: title, keywords: keywords,
                      url: URL(string: "x-apple.systempreferences:\(title)")!, iconPath: "/\(title).appex")
    }

    private static func item(_ title: String, in pane: String = "Keyboard", keywords: [String] = []) -> SettingsEntry {
        SettingsEntry(id: "kb#\(title)", title: title, keywords: keywords, paneTitle: pane,
                      url: URL(string: "x-apple.systempreferences:kb?\(title.filter(\.isLetter))")!,
                      paneURL: keyboardURL, iconPath: "/Keyboard.appex")
    }

    private func search(_ entries: [SettingsEntry]) -> SettingsSearch {
        let search = SettingsSearch()
        search.update(entries: entries)
        return search
    }

    @Test func paneComesBeforeItsItems() {
        let results = search([Self.item("Keyboard Shortcuts"), Self.pane("Keyboard")]).results(for: "keyb", limit: 8)
        #expect(results.map(\.entry.title) == ["Keyboard", "Keyboard Shortcuts"])
    }

    @Test func titleMatchesBeatKeywordMatches() {
        let results = search([
            Self.item("Customize modifier keys", keywords: ["Caps Lock"]),
            Self.item("Use Caps Lock to switch input sources"),
        ]).results(for: "caps", limit: 8)
        #expect(results.map(\.entry.title) == ["Use Caps Lock to switch input sources", "Customize modifier keys"])
        #expect(results[0].match == .wordPrefix)
        #expect(results[1].match == .substring)
        #expect(results[1].matchedIndices.isEmpty)
    }

    @Test func keywordsMatchOnlyAtWordStarts() {
        let entries = search([Self.item("Function Keys", keywords: ["globe key", "F1"])])
        #expect(entries.results(for: "f1", limit: 8).count == 1)
        #expect(entries.results(for: "key", limit: 8).first?.match == .wordPrefix) // the title
        #expect(entries.results(for: "lobe", limit: 8).isEmpty)
    }

    @Test func onlyPanesMatchScatteredLetters() {
        let results = search([Self.pane("Screen Time"), Self.item("Show screen time")]).results(for: "stm", limit: 8)
        #expect(results.map(\.entry.title) == ["Screen Time"])
        #expect(results.first?.match == .fuzzy)
    }

    @Test func usageLiftsAnEntry() {
        let search = search([Self.item("Dictation"), Self.item("Display")])
        #expect(search.results(for: "di", limit: 8).first?.entry.title == "Display")
        search.usageBoost = { $0 == "kb#Dictation" ? 60 : 0 }
        #expect(search.results(for: "di", limit: 8).first?.entry.title == "Dictation")
    }

    @Test func respectsTheLimit() {
        let entries = (0..<20).map { Self.item("Setting \($0)") }
        #expect(search(entries).results(for: "setting", limit: 8).count == 8)
    }

    @Test func itemRowOpensTheItemOrItsPane() {
        let entry = Self.item("Function Keys")
        let row = SystemSettingsPlugin.item(for: SettingsResult(entry: entry, matchedIndices: [0], match: .prefix))
        #expect(row.id == "kb#Function Keys")
        #expect(row.subtitle == "System Settings › Keyboard")
        #expect(row.icon == .file("/Keyboard.appex"))
        #expect(row.actions == [
            ResultAction("Open", .open(entry.url)),
            ResultAction("Open Keyboard", .open(Self.keyboardURL)),
        ])
    }

    @Test func paneRowOnlyOpens() {
        let entry = Self.pane("Keyboard")
        let row = SystemSettingsPlugin.item(for: SettingsResult(entry: entry, matchedIndices: [], match: .exact))
        #expect(row.subtitle == "System Settings")
        #expect(row.actions == [ResultAction("Open", .open(entry.url))])
    }

    @Test func activateIndexesAndReportsNewResults() async throws {
        let tree = ExtensionTree()
        defer { tree.remove() }
        try tree.add(.init(file: "Keyboard", bundleID: "kb", displayName: "Keyboard"))

        var changed = 0
        let plugin = SystemSettingsPlugin(indexer: SettingsIndexer(root: tree.root, preferredLanguages: ["en"]))
        await plugin.activate(PluginContext(resultsDidChange: { changed += 1 }))
        #expect(changed == 1)
        #expect(plugin.results(for: "keyboard").map(\.title) == ["Keyboard"])
        #expect(plugin.iconPaths().map { URL(filePath: $0).lastPathComponent } == ["Keyboard.appex"])
    }
}
