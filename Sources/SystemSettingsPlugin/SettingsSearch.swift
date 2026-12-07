import Foundation
import SwiftCastPluginKit

/// A settings entry in the results, with how it matched the query.
struct SettingsResult: Hashable, Sendable {
    let entry: SettingsEntry
    /// Character offsets into the entry's title; empty when a keyword matched.
    let matchedIndices: [Int]
    let match: MatchQuality
}

/// Ranks settings entries against a query: by title first, then by keyword.
@MainActor
final class SettingsSearch {
    /// Points a pane gains over its items, so "keyboard" lists Keyboard before Keyboard Shortcuts.
    static let paneBonus = 30

    private(set) var entries: [SettingsEntry] = []
    /// How much the user opens each entry, by ID; the app supplies these (see `PluginContext`).
    var usageBoost: (String) -> Int = { _ in 0 }
    /// Prepared candidates, parallel to `entries`.
    private var candidates: [(title: FuzzyMatcher.Candidate, keywords: [FuzzyMatcher.Candidate])] = []

    func update(entries: [SettingsEntry]) {
        self.entries = entries
        candidates = entries.map { entry in
            (FuzzyMatcher.Candidate(entry.title), entry.keywords.map { FuzzyMatcher.Candidate($0) })
        }
    }

    func results(for query: String, limit: Int) -> [SettingsResult] {
        guard let q = FuzzyMatcher.Query(query) else { return [] }
        var scored: [(result: SettingsResult, score: Int)] = []
        for (entry, candidate) in zip(entries, candidates) {
            guard let (result, score) = Self.match(q, entry, candidate) else { continue }
            scored.append((result, score + (entry.isPane ? Self.paneBonus : 0) + usageBoost(entry.id)))
        }
        return scored
            .sorted {
                if $0.result.match != $1.result.match { return $0.result.match > $1.result.match }
                return $0.score > $1.score
            }
            .prefix(limit)
            .map(\.result)
    }

    /// The title's match, or else the best keyword match, or else, for a pane, a fuzzy title
    /// match. A keyword counts only when the query starts it or one of its words (a looser
    /// match across thousands of keywords finds nearly everything) and then reports as a
    /// substring match: it found the entry, not its name.
    private static func match(_ q: FuzzyMatcher.Query, _ entry: SettingsEntry,
                              _ candidate: (title: FuzzyMatcher.Candidate, keywords: [FuzzyMatcher.Candidate]))
        -> (SettingsResult, Int)? {
        let title = FuzzyMatcher.match(q, candidate.title)
        if let title, title.tier.rawValue >= FuzzyMatcher.Tier.substring.rawValue {
            return (SettingsResult(entry: entry, matchedIndices: title.indices, match: title.tier.quality), title.score)
        }
        let keyword = candidate.keywords
            .compactMap { FuzzyMatcher.match(q, $0) }
            .filter { $0.tier.rawValue >= FuzzyMatcher.Tier.wordPrefix.rawValue }
            .max { $0.score < $1.score }
        if let keyword {
            // Below any title substring match, keeping the order among keyword matches.
            let score = FuzzyMatcher.Tier.substring.rawValue - 200 + keyword.score / 10
            return (SettingsResult(entry: entry, matchedIndices: [], match: .substring), score)
        }
        // Letters scattered through a title find a pane, but across hundreds of items they'd
        // find mostly noise.
        guard let title, entry.isPane else { return nil }
        return (SettingsResult(entry: entry, matchedIndices: title.indices, match: title.tier.quality), title.score)
    }
}
