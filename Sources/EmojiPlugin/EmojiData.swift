import Foundation

/// One emoji with its names and keywords, in English and the user's languages.
struct Emoji: Equatable, Sendable {
    let glyph: String
    /// Unicode's group, e.g. "Smileys & Emotion".
    let group: String
    let name: String
    let keywords: [String]
    /// Names in the user's other languages, most preferred first.
    var localNames: [String] = []
    var localKeywords: [String] = []
}

/// Reads the emoji list bundled from Unicode and CLDR (see `scripts/make-emoji-data.swift`):
/// `emoji.tsv` with every emoji in Unicode's order and its English name and keywords, and a
/// `<language>.tsv` of names and keywords for each other language.
enum EmojiData {
    /// Languages with a `<language>.tsv`, besides English.
    static let bundledLanguages = ["zh", "zh-Hant", "ja", "ko", "de", "fr", "es", "pt", "it", "ru"]

    /// The bundled languages among `preferred` (such as `Locale.preferredLanguages`), most
    /// preferred first, at most `limit`. English is always searched, so it isn't listed.
    static func languages(for preferred: [String], limit: Int = 2) -> [String] {
        var result: [String] = []
        for identifier in preferred {
            guard let language = bundledLanguage(for: identifier), !result.contains(language) else { continue }
            result.append(language)
            if result.count == limit { break }
        }
        return result
    }

    /// "zh-Hans-SG" → "zh", "zh-Hant-TW" or "zh-HK" → "zh-Hant", "fr-CA" → "fr"; `nil` for
    /// English and for languages that aren't bundled.
    static func bundledLanguage(for identifier: String) -> String? {
        let locale = Locale(identifier: identifier)
        guard let code = locale.language.languageCode?.identifier else { return nil }
        if code == "zh" {
            let script = locale.language.script?.identifier
            let region = locale.region?.identifier
            let traditional = script == "Hant" || (script == nil && ["TW", "HK", "MO"].contains(region))
            return traditional ? "zh-Hant" : "zh"
        }
        return bundledLanguages.contains(code) ? code : nil
    }

    /// Where the data files are: the resource bundle inside the app, or SwiftPM's when run
    /// from the build folder (tests).
    static var bundle: Bundle {
        if let url = Bundle.main.resourceURL?.appending(path: "SwiftCast_EmojiPlugin.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }

    /// Every emoji, in Unicode's order, with names and keywords in English and `languages`.
    static func load(languages: [String], from bundle: Bundle = bundle) -> [Emoji] {
        guard let url = bundle.url(forResource: "emoji", withExtension: "tsv"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var emojis: [Emoji] = []
        var indexByGlyph: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4 else { continue }
            indexByGlyph[String(fields[0])] = emojis.count
            emojis.append(Emoji(glyph: String(fields[0]), group: String(fields[1]), name: String(fields[2]),
                                keywords: keywords(fields[3])))
        }
        for language in languages {
            guard let url = bundle.url(forResource: language, withExtension: "tsv"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count >= 3, let index = indexByGlyph[String(fields[0])] else { continue }
                emojis[index].localNames.append(String(fields[1]))
                emojis[index].localKeywords += keywords(fields[2])
            }
        }
        return emojis
    }

    private static func keywords(_ field: Substring) -> [String] {
        field.split(separator: "|").map(String.init)
    }
}
