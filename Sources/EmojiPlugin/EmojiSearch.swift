import Foundation

/// Finds emoji by their names and keywords, in English and the user's languages.
///
/// Runs on every keystroke over about 1,900 emoji, so each emoji's terms are folded once up
/// front, and one literal search of all of them rules most emoji out before any term is
/// looked at.
struct EmojiSearch: Sendable {
    private struct Entry: Sendable {
        /// Every term, folded and joined with newlines, to rule out emoji quickly.
        let haystack: String
        let names: [String]
        let keywords: [String]
    }

    private let entries: [Entry]

    init(_ emojis: [Emoji]) {
        entries = emojis.map { emoji in
            let names = ([emoji.name] + emoji.localNames).map(Self.fold)
            let keywords = (emoji.keywords + emoji.localKeywords).map(Self.fold)
            return Entry(haystack: (names + keywords).joined(separator: "\n"), names: names, keywords: keywords)
        }
    }

    /// Case, accents and full/half width removed, so they never matter.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Indices of the emoji matching every word of `query`, best first. Ties go to the
    /// higher `boost` (such as how often the user picked the emoji), then Unicode's order.
    func search(_ query: String, boost: (Int) -> Int = { _ in 0 }) -> [Int] {
        let folded = Self.fold(query)
        let words = folded.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let phrase = words.count > 1 ? words.joined(separator: " ") : nil
        var matches: [(index: Int, score: Int, boost: Int)] = []
        for (index, entry) in entries.enumerated() {
            var total = 0
            for word in words {
                guard entry.haystack.contains(word) else { total = 0; break }
                let score = Self.score(word, entry)
                guard score > 0 else { total = 0; break }
                total += score
            }
            guard total > 0 else { continue }
            if let phrase { total += Self.phraseScore(phrase, entry) }
            matches.append((index, total, boost(index)))
        }
        matches.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.boost != b.boost { return a.boost > b.boost }
            return a.index < b.index
        }
        return matches.map(\.index)
    }

    /// How well `word` matches the emoji: its best name match plus its best keyword match, so
    /// a word that's both in the name and a keyword beats one that's only a keyword. An exact
    /// name outweighs any pair.
    private static func score(_ word: String, _ entry: Entry) -> Int {
        var name = 0
        for candidate in entry.names {
            if candidate == word { name = 12; break }
            if candidate.hasPrefix(word) { name = max(name, 5) }
            else if candidate.contains(" " + word) { name = max(name, 3) }
            else if candidate.contains(word) { name = max(name, 1) }
        }
        var keyword = 0
        for candidate in entry.keywords {
            if candidate == word { keyword = 6; break }
            if candidate.hasPrefix(word) { keyword = max(keyword, 4) }
            else if candidate.contains(word) { keyword = max(keyword, 1) }
        }
        return name + keyword
    }

    /// Extra for a name holding the whole multi-word query, as typed.
    private static func phraseScore(_ phrase: String, _ entry: Entry) -> Int {
        var best = 0
        for name in entry.names {
            if name == phrase { return 12 }
            if name.hasPrefix(phrase) || name.contains(" " + phrase) { best = max(best, 6) }
            else if name.contains(phrase) { best = max(best, 2) }
        }
        return best
    }
}
