import AppKit
import Foundation
import SwiftCastPluginKit
import Testing
@testable import ClipboardPlugin

@MainActor
final class ClipboardStoreTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "SwiftCastTests-\(UUID().uuidString)")
    private var images: URL { folder.appending(path: "clipboard") }
    /// A throwaway preferences domain, removed afterwards.
    private let suite = "SwiftCastTests-\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    deinit {
        // Removing the domain leaves its file behind.
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: URL.libraryDirectory.appending(path: "Preferences/\(suite).plist"))
    }

    /// A fresh connection to the same file each call, so reads after reopening come from disk.
    private func store() -> ClipboardStore {
        let database = try! Database(url: folder.appending(path: "clipboard.db"), schema: ClipboardPlugin.schema)
        return ClipboardStore(database: database, preferences: PluginPreferences(pluginID: "clipboard", defaults: defaults),
                              imageDirectory: images)
    }

    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func texts(_ store: ClipboardStore) -> [String] {
        store.entries.compactMap { if case .text(let text) = $0.content { text } else { nil } }
    }

    private func imageFiles() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []
    }

    @Test func newestFirstAndPersisted() {
        let store = store()
        store.add(.text("one"), at: now)
        store.add(.text("two"), at: now.addingTimeInterval(1))
        #expect(texts(store) == ["two", "one"])
        #expect(texts(self.store()) == ["two", "one"])
    }

    @Test func textWithANulKeepsItAll() {
        store().add(.text("a\u{0}b"), at: now)
        #expect(texts(store()) == ["a\u{0}b"])
    }

    @Test func copyingAgainMovesToTop() {
        let store = store()
        store.add(.text("one"), at: now)
        store.add(.text("two"), at: now.addingTimeInterval(1))
        store.add(.text("one"), at: now.addingTimeInterval(2))
        #expect(texts(store) == ["one", "two"])
        #expect(texts(self.store()) == ["one", "two"])
    }

    @Test func keepsAtMostMaxItemsAndDeletesTheirImages() {
        let store = store()
        #expect(store.maxItems == ClipboardStore.defaultMaxItems)
        store.add(.image(Self.png(width: 2, height: 3)), at: now)
        #expect(imageFiles().count == 1)
        guard case .image(_, let width, let height) = store.entries[0].content else {
            Issue.record("not an image")
            return
        }
        #expect(width == 2 && height == 3)

        store.add(.text("a"), at: now.addingTimeInterval(1))
        store.add(.text("b"), at: now.addingTimeInterval(2))
        store.maxItems = 2
        #expect(texts(store) == ["b", "a"])
        #expect(imageFiles().isEmpty)

        store.add(.text("c"), at: now.addingTimeInterval(3))
        #expect(texts(store) == ["c", "b"])
        let reopened = self.store()
        #expect(reopened.maxItems == 2)
        #expect(texts(reopened) == ["c", "b"])
    }

    @Test func savesMaxItemsInPreferencesAndFollowsOutsideEdits() {
        let store = store()
        for text in ["a", "b", "c"] { store.add(.text(text), at: now) }
        store.maxItems = 5
        #expect(defaults.dictionary(forKey: "clipboard")?["maxItems"] as? Int == 5)
        // Another process, or `defaults write`, changing it; out of range is clamped.
        defaults.set(["maxItems": 0], forKey: "clipboard")
        #expect(store.maxItems == 1)
        #expect(store.entries.count == 1)
        defaults.removeObject(forKey: "clipboard")
        #expect(store.maxItems == ClipboardStore.defaultMaxItems)
        // The default isn't written down.
        store.maxItems = 7
        store.maxItems = ClipboardStore.defaultMaxItems
        #expect(defaults.object(forKey: "clipboard") == nil)
    }

    @Test func prepareSavesAndMeasuresTheImage() throws {
        let prepared = try #require(ClipboardStore.prepare(.image(Self.png(width: 4, height: 5)), imageDirectory: images))
        guard case .image(let file, let width, let height) = prepared.content else {
            Issue.record("not an image")
            return
        }
        #expect(width == 4 && height == 5)
        #expect(imageFiles() == [file])
        #expect(file == "\(prepared.hash).png")
    }

    @Test func theSameImageTwiceKeepsOneFileAndEntry() throws {
        let store = store()
        let png = Self.png(width: 2, height: 2)
        let first = try #require(ClipboardStore.prepare(.image(png), imageDirectory: images))
        store.add(first, at: now)
        store.add(.text("between"), at: now.addingTimeInterval(1))
        let again = try #require(ClipboardStore.prepare(.image(png), imageDirectory: images))
        store.add(again, at: now.addingTimeInterval(2))
        #expect(store.entries.count == 2)
        #expect(store.entries[0].hash == first.hash)
        #expect(imageFiles().count == 1)
    }

    @Test func anImageWhoseFileWasClearedMeanwhileIsDropped() throws {
        let store = store()
        let prepared = try #require(ClipboardStore.prepare(.image(Self.png(width: 1, height: 1)), imageDirectory: images))
        try FileManager.default.removeItem(at: images)
        store.add(prepared, at: now)
        #expect(store.entries.isEmpty)
    }

    @Test func clearDeletesEverything() {
        let store = store()
        store.add(.text("a"), at: now)
        store.add(.image(Self.png(width: 1, height: 1)), at: now.addingTimeInterval(1))
        store.clear()
        #expect(store.entries.isEmpty)
        #expect(self.store().entries.isEmpty)
        #expect(imageFiles().isEmpty)
    }

    static func png(width: Int, height: Int) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }
}

@MainActor
final class ClipboardPluginTests {
    private let suite = "SwiftCastTests-\(UUID().uuidString)"

    deinit {
        // Removing the domain leaves its file behind.
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: URL.libraryDirectory.appending(path: "Preferences/\(suite).plist"))
    }

    private func makePlugin() -> ClipboardPlugin {
        ClipboardPlugin(
            database: .inMemory(schema: ClipboardPlugin.schema),
            preferences: PluginPreferences(pluginID: "clipboard", defaults: UserDefaults(suiteName: suite)!),
            imageDirectory: FileManager.default.temporaryDirectory.appending(path: "SwiftCastTests-\(UUID().uuidString)"))
    }

    @Test func opensWithControlOptionShiftCommandC() {
        let plugin = makePlugin()
        #expect(plugin.defaultViewShortcut == Shortcut(
            keyCode: 8, modifiers: Shortcut.control | Shortcut.option | Shortcut.shift | Shortcut.command))
    }

    @Test func commandRowOpensTheView() {
        let plugin = makePlugin()
        for query in ["cl", "Clip", "clipboard h", "hist"] {
            #expect(plugin.results(for: query).map(\.actions) == [[ResultAction("Open", .openView)]], "\(query)")
        }
        #expect(plugin.results(for: "hist").first?.highlightedIndices == [10, 11, 12, 13])
        #expect(plugin.results(for: "cli").first?.match == .prefix)
        #expect(plugin.results(for: "clipboard history").first?.match == .exact)
        #expect(plugin.results(for: "hist").first?.match == .wordPrefix)
        #expect(plugin.results(for: "ch").first?.match == .initials)
        #expect(plugin.results(for: "ch").first?.highlightedIndices == [0, 10])
        for query in ["", "xyz", "board", "cpy"] {
            #expect(plugin.results(for: query).isEmpty, "\(query)")
        }
    }

    @Test func viewListsAndFiltersEntries() throws {
        let plugin = makePlugin()
        plugin.add(.image(ClipboardStoreTests.png(width: 4, height: 2)))
        plugin.add(.text("\n  Hello world  \nsecond line"))
        let rows = plugin.viewResults(for: "")
        #expect(rows.map(\.title) == ["Hello world", "Image 4×2"])
        #expect(rows[0].actions == [
            ResultAction("Paste", .paste("\n  Hello world  \nsecond line")),
            ResultAction("Copy", .copy("\n  Hello world  \nsecond line")),
        ])
        #expect(rows[0].preview == .text("\n  Hello world  \nsecond line"))
        let url = try #require({ if case .image(let url) = rows[1].preview { url } else { nil } }())
        #expect(rows[1].actions == [ResultAction("Paste", .pasteImage(url)), ResultAction("Copy", .copyImage(url))])
        #expect(FileManager.default.fileExists(atPath: url.path))

        #expect(plugin.viewResults(for: "SECOND").map(\.title) == ["Hello world"])
        #expect(plugin.viewResults(for: "ima").map(\.title) == ["Image 4×2"])
        #expect(plugin.viewResults(for: "nothing").isEmpty)
    }

    @Test func searchIgnoresCaseAndAccents() {
        let plugin = makePlugin()
        plugin.add(.text("Café au lait"))
        plugin.add(.text("plain"))
        for query in ["cafe", "CAFÉ", "Café au", " lait "] {
            #expect(plugin.viewResults(for: query).map(\.title) == ["Café au lait"], "\(query)")
        }
    }

    @Test func clearedHistoryDoesNotShowOldRows() {
        let plugin = makePlugin()
        plugin.add(.text("old"))
        #expect(plugin.viewResults(for: "").map(\.title) == ["old"])
        plugin.performSettingsAction("clearHistory")
        plugin.add(.text("new"))
        #expect(plugin.viewResults(for: "").map(\.title) == ["new"])
    }

    @Test func previewDetailIsAskedForTheSelectedRow() throws {
        let plugin = makePlugin()
        plugin.add(.image(ClipboardStoreTests.png(width: 4, height: 2)))
        plugin.add(.text("héllo"))
        let rows = plugin.viewResults(for: "")
        #expect(rows.allSatisfy { $0.previewDetail == nil })
        let text = try #require(plugin.previewDetail(for: rows[0]))
        #expect(text.hasPrefix("5 characters · Copied "))
        let image = try #require(plugin.previewDetail(for: rows[1]))
        #expect(image.hasPrefix("4×2 · Copied "))
    }

    @Test func previewDetailCountsCharacters() throws {
        let plugin = makePlugin()
        plugin.add(.text("x"))
        plugin.add(.text("中文👍🏽"))
        var rows = plugin.viewResults(for: "")
        #expect(try #require(plugin.previewDetail(for: rows[1])).hasPrefix("1 character · Copied "))
        #expect(try #require(plugin.previewDetail(for: rows[0])).hasPrefix("3 characters · Copied "))
        #expect(try #require(plugin.previewDetail(for: rows[0])).hasPrefix("3 characters · Copied "))  // kept

        // Cleared, the history reuses IDs; a new entry under an old ID is counted afresh,
        // whether or not its row was made yet.
        let oldID = rows[0].id
        plugin.performSettingsAction("clearHistory")
        plugin.add(.text("a"))
        plugin.add(.text("bb"))
        let stale = ResultItem(id: oldID, title: "", icon: plugin.icon, actions: [])
        #expect(try #require(plugin.previewDetail(for: stale)).hasPrefix("2 characters · "))  // "bb"
        rows = plugin.viewResults(for: "")
        let entry = try #require(rows.first { $0.id == oldID })
        #expect(try #require(plugin.previewDetail(for: entry)).hasPrefix("2 characters · "))
    }

    @Test func maxItemsSettingPrunes() {
        let plugin = makePlugin()
        for text in ["a", "b", "c"] { plugin.add(.text(text)) }
        plugin.setSetting("maxItems", to: .int(2))
        #expect(plugin.viewResults(for: "").count == 2)
        plugin.setSetting("maxItems", to: .int(0))
        #expect(plugin.store.maxItems == 1)
        #expect(plugin.settingsSections()[0].rows[0].control == .number(1, range: 1...999_999))
        plugin.setSetting("maxItems", to: .int(999_999))
        #expect(plugin.store.maxItems == 999_999)
        plugin.setSetting("maxItems", to: .int(1_000_000))
        #expect(plugin.store.maxItems == 999_999)
    }

    @Test func titleIsFirstLineCut() {
        #expect(ClipboardPlugin.title(for: "  \n\t x \n y") == "x")
        let long = String(repeating: "a", count: 200)
        #expect(ClipboardPlugin.title(for: long) == String(repeating: "a", count: 120) + "…")
    }

    @Test func skipsSecretsAndFiles() {
        #expect(ClipboardMonitor.shouldRecord([.string]))
        #expect(!ClipboardMonitor.shouldRecord([]))
        #expect(!ClipboardMonitor.shouldRecord([.string, .init("org.nspasteboard.ConcealedType")]))
        #expect(!ClipboardMonitor.shouldRecord([.fileURL, .string]))
    }
}
