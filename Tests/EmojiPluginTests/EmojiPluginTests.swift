import Foundation
import SwiftCastPluginKit
import Testing
@testable import EmojiPlugin

struct EmojiDataTests {
    @Test func loadsEveryEmojiInUnicodesOrder() {
        let emojis = EmojiData.load(languages: [])
        #expect(emojis.count > 1800)
        #expect(emojis.first?.glyph == "😀")
        #expect(emojis.first?.name == "grinning face")
        #expect(emojis.first?.group == "Smileys & Emotion")
        #expect(emojis.first?.keywords.contains("happy") == true)
    }

    @Test func leavesOutSkinTonesAndComponents() {
        let glyphs = Set(EmojiData.load(languages: []).map(\.glyph))
        #expect(glyphs.contains("👍"))
        #expect(!glyphs.contains("👍🏽"))
        #expect(!glyphs.contains("🏽"))
    }

    @Test func addsNamesInOtherLanguages() {
        let joy = EmojiData.load(languages: ["zh"]).first { $0.glyph == "😂" }
        #expect(joy?.name == "face with tears of joy")
        #expect(joy?.localNames == ["笑哭了"])
        #expect(joy?.localKeywords.contains("大笑") == true)
    }

    @Test func mapsPreferredLanguagesToBundledOnes() {
        #expect(EmojiData.languages(for: ["zh-Hans-SG", "en-US", "zh-Hant-SG", "fr-SG"]) == ["zh", "zh-Hant"])
        #expect(EmojiData.languages(for: ["en-US", "fr-CA"]) == ["fr"])
        #expect(EmojiData.languages(for: ["zh-HK"]) == ["zh-Hant"])
        #expect(EmojiData.languages(for: ["en-GB", "nl-NL"]) == [])
    }
}

struct EmojiSearchTests {
    private static let emojis = EmojiData.load(languages: ["zh"])
    private let search = EmojiSearch(Self.emojis)

    private func glyphs(_ query: String, boost: (Int) -> Int = { _ in 0 }) -> [String] {
        search.search(query, boost: boost).map { Self.emojis[$0].glyph }
    }

    @Test func findsByEnglishNameAndKeyword() {
        #expect(glyphs("fire").first == "🔥")
        #expect(glyphs("joy").first == "😂")
        #expect(glyphs("thumbs up").first == "👍")
        #expect(glyphs("FIRE").first == "🔥")
    }

    @Test func findsByLocalNameAndKeyword() {
        #expect(glyphs("笑哭了").first == "😂")
        #expect(glyphs("大笑").contains("😂"))
        #expect(glyphs("火焰").first == "🔥")
    }

    @Test func everyWordMustMatch() {
        let results = glyphs("cat joy")
        #expect(results.first == "😹")
        #expect(!results.contains("😂"))
        #expect(glyphs("zzqx").isEmpty)
        #expect(glyphs("  ").isEmpty)
    }

    @Test func boostBreaksTies() {
        // Both have "joy" in their name and keywords; Unicode lists 😂 first.
        #expect(glyphs("joy").prefix(2) == ["😂", "😹"])
        let cat = Self.emojis.firstIndex { $0.glyph == "😹" }!
        #expect(glyphs("joy") { $0 == cat ? 5 : 0 }.prefix(2) == ["😹", "😂"])
    }
}

@MainActor
final class EmojiPluginTests {
    private let file = FileManager.default.temporaryDirectory
        .appending(path: "SwiftCastTests-\(UUID().uuidString)/emoji.db")

    deinit {
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
    }

    private func plugin(languages: [String] = ["zh"]) async -> EmojiPlugin {
        let database = try! Database(url: file, schema: EmojiPlugin.schema)
        let plugin = EmojiPlugin(database: database, languages: languages)
        await plugin.activate(PluginContext())
        return plugin
    }

    @Test func offersTheViewForEmojiOrTheLocalWord() async {
        let plugin = await plugin()
        #expect(plugin.results(for: "emo").first?.actions.first?.effect == .openView)
        #expect(plugin.results(for: "表情").first?.title == "Emoji")
        #expect(plugin.results(for: "").isEmpty)
        #expect(plugin.results(for: "fire").isEmpty)
    }

    @Test func rowsPasteAndCopyTheEmoji() async {
        let plugin = await plugin()
        let fire = plugin.viewResults(for: "fire").first
        #expect(fire?.title == "🔥")
        #expect(fire?.actions.map(\.effect) == [.paste("🔥"), .copy("🔥")])
        #expect(fire?.previewDetail == "火焰 · fire")
    }

    @Test func emptySearchListsRecentFirstWithoutRepeats() async {
        let plugin = await plugin()
        let all = plugin.viewResults(for: "")
        #expect(all.first?.title == "😀")
        let fire = plugin.viewResults(for: "fire")[0]
        plugin.didPerform(fire.actions[0], on: fire)
        let heart = plugin.viewResults(for: "red heart")[0]
        plugin.didPerform(heart.actions[1], on: heart)

        let rows = plugin.viewResults(for: "")
        #expect(rows.prefix(3).map(\.title) == ["❤️", "🔥", "😀"])
        #expect(rows.count == all.count)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }

    @Test func recentsPersistAndClear() async {
        let first = await plugin()
        let fire = first.viewResults(for: "fire")[0]
        first.didPerform(fire.actions[0], on: fire)
        first.didPerform(fire.actions[0], on: fire)

        let second = await plugin()
        #expect(second.recents.entries.map(\.glyph) == ["🔥"])
        #expect(second.recents.count(of: "🔥") == 2)
        second.performSettingsAction("clearRecents")
        #expect(second.viewResults(for: "").first?.title == "😀")
        let third = await plugin()
        #expect(third.recents.entries.isEmpty)
    }

    @Test func searchIsFastEnoughForEveryKeystroke() async {
        let plugin = await plugin()
        let start = ContinuousClock.now
        for query in ["s", "sm", "smi", "smil", "smile"] { _ = plugin.viewResults(for: query) }
        #expect(ContinuousClock.now - start < .milliseconds(100))
    }
}
