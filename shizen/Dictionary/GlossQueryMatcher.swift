//
//  GlossQueryMatcher.swift
//  shizen
//
//  How well an English search query matches one JMdict sense's glossary
//  ("life; living", "(one's) life", "to be given (e.g. life, talent)").
//

import Foundation

struct GlossQueryMatcher {
    /// Bucket for a sense whose glossary does not mention the query at all.
    static let noMatch = 100

    private let normalizedQuery: String
    private let wholeWord: NSRegularExpression
    private let wordPrefix: NSRegularExpression

    /// Nil when the query has no Latin letters (kana/kanji search ranks by headword and score only).
    init?(query: String) {
        guard query.unicodeScalars.contains(where: { $0.isASCII && CharacterSet.letters.contains($0) }) else {
            return nil
        }
        let normalized = Self.normalizeItem(query)
        guard !normalized.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: normalized)
        guard let wholeWord = try? NSRegularExpression(pattern: "\\b\(escaped)\\b"),
              let wordPrefix = try? NSRegularExpression(pattern: "\\b\(escaped)")
        else { return nil }
        self.normalizedQuery = normalized
        self.wholeWord = wholeWord
        self.wordPrefix = wordPrefix
    }

    /// Lower is better; nil when no gloss item mentions the query.
    /// - 0: the first gloss item is the query ("life", "(one's) life", "to eat")
    /// - 1: a later gloss item is the query ("force; vigor; …; life")
    /// - 2: a short item contains it as a word ("life force")
    /// - 3: a longer item contains it as a word
    /// - 4: only inside parentheses ("to be given (e.g. life, talent)")
    /// - 5: only as the start of a longer word ("lifetime")
    func relevance(ofGlossary glossary: String) -> Int? {
        var best: Int?
        for (index, item) in Self.items(of: glossary).enumerated() {
            guard let tier = tier(of: item, index: index) else { continue }
            best = min(best ?? tier, tier)
            if tier == 0 { break }
        }
        return best
    }

    /// Text for a one-line result row: the first gloss item, plus the item the query matched
    /// when that is a later one, so a search for "life" shows 勢い as "force; … life", not "force".
    func displayGloss(forGlossary glossary: String) -> String {
        let items = Self.items(of: glossary)
        guard let first = items.first else { return glossary }
        guard tier(of: first, index: 0) == nil else { return first }
        var bestIndex: Int?
        var bestTier = Int.max
        for (index, item) in items.enumerated().dropFirst() {
            if let tier = tier(of: item, index: index), tier < bestTier {
                bestTier = tier
                bestIndex = index
            }
        }
        guard let bestIndex else { return first }
        let separator = bestIndex == 1 ? "; " : "; … "
        return first + separator + items[bestIndex]
    }

    private func tier(of item: String, index: Int) -> Int? {
        let bare = Self.collapseSpaces(Self.stripParentheticals(item)).lowercased()
        if Self.normalizeItem(item) == normalizedQuery || bare == normalizedQuery {
            return index == 0 ? 0 : 1
        }
        if matches(wholeWord, bare) {
            return bare.split(separator: " ").count <= 3 ? 2 : 3
        }
        let lowered = item.lowercased()
        if matches(wholeWord, lowered) { return 4 }
        if matches(wordPrefix, lowered) { return 5 }
        return nil
    }

    private func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Splits on `;` outside parentheses: "to run (between; of a rail service); to connect"
    /// is two items, not three.
    private static func items(of glossary: String) -> [String] {
        var items: [String] = []
        var current = ""
        var depth = 0
        for c in glossary {
            if c == "(" { depth += 1 } else if c == ")" { depth = max(0, depth - 1) }
            if c == ";" && depth == 0 {
                items.append(current)
                current = ""
            } else {
                current.append(c)
            }
        }
        items.append(current)
        return items
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// "(one's) life" → "life", "To Eat" → "eat", "a cat." → "cat".
    private static func normalizeItem(_ text: String) -> String {
        var s = collapseSpaces(stripParentheticals(text)).lowercased()
        for prefix in ["to ", "a ", "an ", "the "] where s.hasPrefix(prefix) {
            s.removeFirst(prefix.count)
            break
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
    }

    private static func stripParentheticals(_ text: String) -> String {
        var out = ""
        var depth = 0
        for c in text {
            if c == "(" {
                depth += 1
            } else if c == ")" {
                depth = max(0, depth - 1)
            } else if depth == 0 {
                out.append(c)
            }
        }
        return out
    }

    private static func collapseSpaces(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
