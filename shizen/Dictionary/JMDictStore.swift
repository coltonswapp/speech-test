//
//  JMDictStore.swift
//  shizen
//
//  Read-only access to bundled jmdict.sqlite (JMdict subset).
//

import Foundation
import GRDB

struct JMDictEntry: Decodable, FetchableRecord, Equatable {
    let id: Int64
    let sequence: Int
    let expression: String
    let reading: String
    /// When set, preferred yomi for this row (e.g. disambiguate 今日+は vs こんにちは).
    let primaryReading: String?
    let glossary: String
    let info: String?
    let tags: String?
    let score: Int?

    enum CodingKeys: String, CodingKey {
        case id, sequence, expression, reading
        case primaryReading = "primary_reading"
        case glossary, info, tags, score
    }

    /// Yomi to show in UI: `primary_reading` when present, else `reading`.
    var displayReading: String {
        if let p = primaryReading?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty {
            return p
        }
        return reading
    }
}

/// Result of resolving a tapped token surface to JMdict entries.
struct JMDictLookupResult {
    /// Which step of `JMDictStore.lookup` produced `entries`. `tailTrim` and `prefix`
    /// are guesses and often name a different word than the one tapped.
    enum MatchKind: String {
        case none
        case lemmaGuess
        case exact
        case honorificStem
        case tailTrim
        case prefix
    }

    let surface: String
    let entries: [JMDictEntry]
    var matchKind: MatchKind = .none
    /// Set when `surface` is kana and one entry clearly owns that reading (ここ → 此処, a word
    /// usually written in kana), even though another entry outscores it (個々). That entry
    /// becomes `primaryEntry`, and `isContextSensitiveKanaLookup` trusts it.
    var preferredKanaSequence: Int? = nil

    /// Headword expression when lookup resolved to a different form than `surface` (e.g. 歩いて → 歩く).
    /// Nil for a word usually written in kana: ここ is not "→ 此処", it is just ここ.
    var dictionaryForm: String? {
        guard let primary = primaryEntry else { return nil }
        if preferredKanaSequence == primary.sequence, primary.isUsuallyKana { return nil }
        let expr = primary.expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty, expr != surface else { return nil }
        return expr
    }

    /// Preferred yomi for `dictionaryForm`, when present.
    var dictionaryFormReading: String? {
        guard dictionaryForm != nil, let primary = primaryEntry else { return nil }
        let reading = primary.displayReading.trimmingCharacters(in: .whitespacesAndNewlines)
        return reading.isEmpty ? nil : reading
    }

    /// Highest-scored headword, whether or not it differs from `surface`.
    var resolvedLemma: String? {
        let expr = primaryEntry?.expression.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return expr.isEmpty ? nil : expr
    }

    /// `entries` with the preferred kana entry's rows first (ここ: 此処 before 個々); otherwise unchanged.
    var rankedEntries: [JMDictEntry] {
        guard let preferredKanaSequence else { return entries }
        return entries.filter { $0.sequence == preferredKanaSequence }
            + entries.filter { $0.sequence != preferredKanaSequence }
    }

    /// Rows of the entry the lookup settled on (all senses of `primaryEntry`'s sequence).
    var primaryEntryRows: [JMDictEntry] {
        guard let primary = primaryEntry else { return [] }
        return entries.filter { $0.sequence == primary.sequence }
    }

    var primaryEntry: JMDictEntry? {
        if let preferredKanaSequence,
           let preferred = entries
               .filter({ $0.sequence == preferredKanaSequence })
               .max(by: { ($0.score ?? 0) < ($1.score ?? 0) }) {
            return preferred
        }
        return entries.max(by: { ($0.score ?? 0) < ($1.score ?? 0) }) ?? entries.first
    }
}

extension JMDictEntry {
    /// JMdict's "word usually written using kana alone" (`uk`) on this sense.
    var isUsuallyKana: Bool {
        guard let tags else { return false }
        return tags.contains("usually written using kana alone")
            || tags.split(separator: " ").contains("uk")
    }
}

final class JMDictStore {
    static let shared = JMDictStore()

    private var dbQueue: DatabaseQueue?

    private init() {
        openDatabaseIfNeeded()
    }

    private func openDatabaseIfNeeded() {
        guard dbQueue == nil else { return }
        guard let url = Self.jmdictSQLiteURL() else {
            shizenLog("JMDictStore: jmdict.sqlite not found in bundle")
            return
        }
        var config = Configuration()
        config.readonly = true
        do {
            dbQueue = try DatabaseQueue(path: url.path, configuration: config)
        } catch {
            shizenLog("JMDictStore: failed to open DB: \(error)")
        }
    }

    /// Looks up entries for a surface string: inflected-form → lemma (when recognized, including i-adjective くて/かった), exact match, lemma again, honorific お/ご/御 stem, tail trim, then a conservative expression prefix.
    func entries(forSurface surface: String) -> [JMDictEntry] {
        lookup(forSurface: surface).entries
    }

    func lookup(forSurface surface: String, inSentence sentence: String? = nil, tokenReading: String? = nil) -> JMDictLookupResult {
        let trimmed = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return JMDictLookupResult(surface: trimmed, entries: [])
        }

        openDatabaseIfNeeded()
        guard let dbQueue else {
            return JMDictLookupResult(surface: trimmed, entries: [])
        }

        let treatAsRenyoStem = Self.continuativeAuxiliaryFollows(trimmed, in: sentence)
        let preferIkuOverOkonau = Self.surfacePrefersIkuOverOkonau(trimmed, in: sentence)
        // Furigana expansion reads JMdict — do it before this queue's read so lemma
        // alignment cannot re-enter GRDB (Database methods are not reentrant).
        let surfaceKana = tokenReading ?? JapaneseTokenizer.hiraganaReading(for: trimmed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var result: [JMDictEntry] = []
        var matchKind: JMDictLookupResult.MatchKind = .none
        do {
            try dbQueue.read { db in
                if let tokenReading {
                    // A written headword can also be a different verb's potential.
                    // Require agreement in both spelling and pronunciation.
                    let exact = try Self.expressionMatch(in: db, expression: trimmed)
                        .filter { $0.displayReading == tokenReading }
                    if !exact.isEmpty {
                        result = exact
                        matchKind = .exact
                        return
                    }
                    for lemma in ConjugationForm.voiceLemmaCandidates(trimmed) where lemma != trimmed {
                        let matches = try Self.expressionMatch(in: db, expression: lemma).filter { entry in
                            ConjugationForm.reading(
                                surface: trimmed, lemma: lemma, lemmaReading: entry.displayReading, tags: entry.tags
                            ) == tokenReading
                        }
                        if !matches.isEmpty {
                            result = matches
                            matchKind = .lemmaGuess
                            return
                        }
                    }
                }
                if treatAsRenyoStem || Self.looksInflectedForLemmaGuess(trimmed),
                   let rows = try bestLemmaGuessExactMatch(
                    in: db,
                    surface: trimmed,
                    treatAsRenyoStem: treatAsRenyoStem,
                    surfaceKana: surfaceKana,
                    preferIkuOverOkonau: preferIkuOverOkonau
                   ), !rows.isEmpty {
                    result = rows
                    matchKind = .lemmaGuess
                    return
                }
                if let rows = try exactMatch(in: db, surface: trimmed), !rows.isEmpty {
                    result = rows
                    matchKind = .exact
                    return
                }
                // たら / たり guesses wait until here so 当たり and やたら keep their own entries.
                if let rows = try bestLemmaGuessExactMatch(
                    in: db,
                    surface: trimmed,
                    surfaceKana: surfaceKana,
                    preferIkuOverOkonau: preferIkuOverOkonau,
                    includeTaraTari: true
                ), !rows.isEmpty {
                    result = rows
                    matchKind = .lemmaGuess
                    return
                }
                // お隣 and ご期待 are not headwords; 隣 and 期待 are. Prefer that over
                // prefix-jumping to お隣さん.
                if let stem = Self.honorificPrefixSplit(trimmed)?.stem,
                   let rows = try exactMatch(in: db, surface: stem), !rows.isEmpty {
                    result = rows
                    matchKind = .honorificStem
                    return
                }
                // Tail trim: conjugated forms. Skip when the surface is a known i-adjective
                // inflection (うるさくて) — prefix matches like うる (to sell) are worse than a miss.
                if Self.iAdjectiveLemmaCandidate(surface: trimmed) == nil {
                    var shortened = trimmed
                    while shortened.count > 1 {
                        shortened = String(shortened.dropLast())
                        if let rows = try exactMatch(in: db, surface: shortened), !rows.isEmpty {
                            if Self.shouldRejectSpuriousSingleKanjiTailMatch(trimmed: shortened, original: trimmed)
                                || Self.shouldRejectKanjiSuffixTailMatch(trimmed: shortened, original: trimmed)
                                || Self.shouldRejectConjugationRemainderTailMatch(trimmed: shortened, original: trimmed)
                                || Self.shouldRejectKatakanaSuffixTailMatch(trimmed: shortened, original: trimmed) {
                                continue
                            }
                            result = rows
                            matchKind = .tailTrim
                            return
                        }
                    }
                }
                result = try prefixMatchExpression(in: db, surface: trimmed, limit: 20)
                    .filter { !Self.shouldRejectLongerPrefixMatch(surface: trimmed, matchExpression: $0.expression) }
                if !result.isEmpty {
                    matchKind = .prefix
                }
            }
        } catch {
            shizenLog("JMDictStore: query error: \(error)")
        }
        var lookup = JMDictLookupResult(surface: trimmed, entries: result, matchKind: matchKind)
        if matchKind == .exact || matchKind == .lemmaGuess {
            lookup.preferredKanaSequence = Self.preferredKanaSequence(surface: trimmed, entries: result)
        }
        return lookup
    }

    /// Kana a learner usually sees for these words, pinned where JMdict's scores pick a rarer
    /// one (いる → 要る "to need", なる → 生る "to bear fruit"). Value is the headword expression.
    static let pinnedKanaHeadwords: [String: String] = [
        "いる": "居る",
        "ある": "有る",
        "なる": "成る",
        "する": "為る",
    ]

    /// Grammar pieces whose "usually kana" reading belongs to an unrelated noun
    /// (ます → 鱒 "trout", して → 仕手, だし → 出し). Never resolved by kana preference.
    static let kanaPreferenceExclusions: Set<String> = ["ます", "して", "だし"]

    /// The entry that owns a kana `surface` as its reading, or nil when it is a toss-up.
    ///
    /// 1. A pin in `pinnedKanaHeadwords`.
    /// 2. Among common entries tagged "usually written in kana" whose reading is `surface`:
    ///    the only one, or one that scores at least double the next (ここ → 此処 over 個々,
    ///    ある → 有る over 或る).
    ///
    /// Only "usually written in kana" entries qualify. A plain score pick turns particles into
    /// nouns (よ → 世, の → 野). Still nil when:
    /// - a kana headword spelled like `surface` has a score of its own (よ, で, もう);
    ///   score-0 ones (こと, ため) do not block.
    /// - a more common word of the same kind shares the reading (かむ: 噛む over 擤む,
    ///   ひく: 引く over 轢く). A different kind does not block (ここ: noun 個々 vs pronoun 此処).
    static func preferredKanaSequence(surface: String, entries: [JMDictEntry]) -> Int? {
        guard isKanaOnly(surface), !entries.isEmpty,
              !kanaPreferenceExclusions.contains(surface) else { return nil }

        if let pinned = pinnedKanaHeadwords[surface],
           let row = entries.first(where: { $0.expression == pinned }) {
            return row.sequence
        }

        let sameSpellingScore = entries
            .filter { $0.expression == surface }
            .map { $0.score ?? 0 }
            .max() ?? 0
        guard sameSpellingScore == 0 else { return nil }

        struct Candidate {
            let sequence: Int
            var score: Int
            var usuallyKana: Bool
            /// From the first sense seen (entries arrive in sense order within a sequence).
            let kind: String
        }
        var bySequence: [Int: Candidate] = [:]
        var order: [Int] = []
        for row in entries where row.expression != surface
            && (row.reading == surface || row.primaryReading == surface) {
            let score = row.score ?? 0
            if var existing = bySequence[row.sequence] {
                existing.score = max(existing.score, score)
                existing.usuallyKana = existing.usuallyKana || row.isUsuallyKana
                bySequence[row.sequence] = existing
            } else {
                order.append(row.sequence)
                bySequence[row.sequence] = Candidate(
                    sequence: row.sequence,
                    score: score,
                    usuallyKana: row.isUsuallyKana,
                    kind: wordKind(row.tags)
                )
            }
        }
        let common = order.compactMap { bySequence[$0] }.filter { $0.score > 0 }

        let ranked = common.filter(\.usuallyKana).sorted { $0.score > $1.score }
        guard let top = ranked.first else { return nil }
        if ranked.count > 1, top.score < ranked[1].score * 2 { return nil }
        let outranked = common.contains {
            !$0.usuallyKana && $0.kind == top.kind && $0.score * 2 > top.score * 3
        }
        return outranked ? nil : top.sequence
    }

    /// Coarse word kind from a JMdict tag string (codes like "v5k" or labels like "Godan verb").
    private static func wordKind(_ tags: String?) -> String {
        let lower = (tags ?? "").lowercased()
        let codes = lower.split(separator: " ").map(String.init)
        if codes.contains(where: { $0.hasPrefix("v5") || $0.hasPrefix("v1") || $0 == "vk" })
            || lower.contains("godan verb") || lower.contains("ichidan verb") {
            return "verb"
        }
        if codes.contains("adj-i") { return "adj-i" }
        if codes.contains("adj-na") { return "adj-na" }
        if codes.first == "n" || lower.hasPrefix("noun") { return "n" }
        return codes.first ?? ""
    }

    /// Entries whose headword `expression` is exactly `expression`. A shared reading does not count.
    func entries(matchingExpression expression: String) -> [JMDictEntry] {
        let trimmed = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        openDatabaseIfNeeded()
        guard let dbQueue else { return [] }
        do {
            return try dbQueue.read { db in
                try Self.expressionMatch(in: db, expression: trimmed)
            }
        } catch {
            shizenLog("JMDictStore: query error: \(error)")
            return []
        }
    }

    /// True when some row's `expression` equals `surface`. Reading-only hits do not count.
    func hasExactExpressionMatch(for surface: String) -> Bool {
        let trimmed = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        openDatabaseIfNeeded()
        guard let dbQueue else { return false }
        do {
            return try dbQueue.read { db in
                try Self.hasExactExpressionMatch(in: db, expression: trimmed)
            }
        } catch {
            shizenLog("JMDictStore: query error: \(error)")
            return false
        }
    }

    /// Kana written with no kanji, where the winning JMdict row is not that word.
    ///
    /// Trusted: the winning `expression` is the surface (`です`, or `あかん` when that
    /// row wins), and a real inflection whose reading lines up when the surface is not
    /// itself a headword (`たべた` → `食べる`).
    ///
    /// Untrusted: no entries, a shared reading (`わ` → `は`), or an auxiliary strip that
    /// collides with a real headword (`みたい` → `見る` while `みたい` is its own word).
    /// `sentence` only distinguishes a continuative stem (遅れ before そう) from a noun.
    func isContextSensitiveKanaLookup(
        _ lookup: JMDictLookupResult,
        inSentence sentence: String? = nil
    ) -> Bool {
        let surface = lookup.surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isKanaOnly(surface) else { return false }
        guard let primary = lookup.primaryEntry else { return true }
        let expression = primary.expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if expression == surface { return false }
        // ここ → 此処, すごい → 凄い: the entry clearly owns this kana reading.
        if let preferred = lookup.preferredKanaSequence, primary.sequence == preferred { return false }
        if hasExactExpressionMatch(for: surface) { return true }
        if inflectionReadingLinesUp(surface: surface, entry: primary, inSentence: sentence) {
            return false
        }
        return true
    }

    /// True when some row has `expression`, `reading`, or `primary_reading` equal to `surface` (no prefix/tail heuristics).
    func hasExactLexicalMatch(for surface: String) -> Bool {
        openDatabaseIfNeeded()
        guard let dbQueue, !surface.isEmpty else { return false }
        do {
            return try dbQueue.read { db in
                try Self.hasExactLexicalMatch(in: db, surface: surface)
            }
        } catch {
            shizenLog("JMDictStore: query error: \(error)")
            return false
        }
    }

    /// Only these `X+は` runs may merge to a single lookup surface. Everything else (e.g. 今日+は as topic) stays split,
    /// so a trailing topic は never joins the previous token unless the whole string is a known compound (not 今日+は).
    private static let mergeCompoundWithTrailingHa: Set<String> = [
        "では", "には", "からは", "とは", "ならは", "までは", "までには", "にしては", "としては",
    ]

    /// Two surface tokens (e.g. いい + 天気) may both be in JMdict as one phrase; we keep them separate for tap/highlight
    /// so each word can be looked up and underlined on its own.
    private static let doNotMergeConsecutiveTokenSurfaces: Set<String> = [
        "いい天気", "良い天気",
    ]

    /// Consecutive tokens that were split for intentional lookup/UI must not be merged back (tokenizer + lookup).
    static func mustKeepSplit(mergedSurface: String) -> Bool {
        doNotMergeConsecutiveTokenSurfaces.contains(mergedSurface)
    }

    /// When MeCab/IPADic picks a low-frequency or non-dictionary reading for an ambiguous kanji
    /// headword, prefer the highest-scored JMdict reading (e.g. 柵 → さく, not しがらみ;
    /// 一人 → ひとり, not いちにん).
    func preferredFuriganaReading(forExpression expression: String, mecabReading: String) -> String {
        preferredKanjiRubyReading(
            wordSurface: expression,
            wordReading: mecabReading,
            rubySurface: expression,
            rubyReading: mecabReading,
            in: expression
        )
    }

    /// Refines kanji-only ruby using the parent MeCab token (e.g. 辛 + つら ← 辛い/つらい → 辛 + から).
    func preferredKanjiRubyReading(
        wordSurface: String,
        wordReading: String,
        rubySurface: String,
        rubyReading: String,
        in sentence: String,
        at range: Range<String.Index>? = nil,
        wordDictionaryForm: String? = nil
    ) -> String {
        let trimmedWord = wordSurface.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRuby = rubySurface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRuby.isEmpty else { return rubyReading }

        if let corrected = Self.correctOclockRubyReading(
            rubySurface: trimmedRuby,
            rubyReading: rubyReading,
            range: range,
            in: sentence
        ) {
            return corrected
        }

        if let corrected = Self.correctKataHouRubyReading(
            rubySurface: trimmedRuby,
            rubyReading: rubyReading,
            range: range,
            in: sentence
        ) {
            return corrected
        }

        if let corrected = Self.correctImaKonRubyReading(
            rubySurface: trimmedRuby,
            rubyReading: rubyReading,
            range: range,
            in: sentence
        ) {
            return corrected
        }

        if let corrected = Self.correctAidaKanRubyReading(
            wordSurface: trimmedWord,
            rubySurface: trimmedRuby,
            rubyReading: rubyReading,
            range: range,
            in: sentence
        ) {
            return corrected
        }

        if let corrected = Self.correctIkuOkonauRubyReading(
            wordSurface: trimmedWord,
            wordReading: wordReading,
            wordDictionaryForm: wordDictionaryForm,
            rubySurface: trimmedRuby,
            rubyReading: rubyReading,
            range: range,
            in: sentence
        ) {
            return corrected
        }

        // MeCab may emit a lone kanji stem (行こう → 行 + こう); trust its kanji-only ruby for that token.
        if trimmedWord == trimmedRuby,
           Self.isSingleUnifiedKanjiExpression(trimmedRuby) {
            return rubyReading
        }

        openDatabaseIfNeeded()
        guard let dbQueue else { return rubyReading }

        guard var lookupExpression = furiganaLookupExpression(
            wordSurface: trimmedWord,
            wordDictionaryForm: wordDictionaryForm,
            rubySurface: trimmedRuby,
            range: range,
            in: sentence
        ) else {
            return rubyReading
        }
        // MeCab often splits 初めまして as 初め+まして. The only exact 初め row is
        // the rare ぞめ suffix; extend to the longer greeting when it is on the page.
        // Kana the extended headword adds after the word (大食 + い → 大食い). That kana is
        // already on the page, so it must not be repeated in the ruby.
        var extendedKana = ""
        if let longer = kanaExtendedExactMatch(
            wordSurface: trimmedWord,
            rubySurface: trimmedRuby,
            range: range,
            in: sentence
        ) {
            if longer.hasPrefix(lookupExpression), lookupExpression == trimmedWord {
                extendedKana = String(longer.dropFirst(trimmedWord.count))
            }
            lookupExpression = longer
        }

        do {
            let rows = try dbQueue.read { db in
                try JMDictEntry.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM entries
                        WHERE expression = ?
                        ORDER BY score DESC, id ASC
                        """,
                    arguments: [lookupExpression]
                )
            }
            guard !rows.isEmpty else { return rubyReading }

            let topRow = rows.max(by: { ($0.score ?? 0) < ($1.score ?? 0) }) ?? rows[0]
            let compareReading = lookupExpression == trimmedWord ? wordReading : rubyReading
            let chosenLemmaReading = Self.preferredReadingAmongAlternates(
                forExpression: lookupExpression,
                mecabReading: compareReading,
                rows: rows,
                in: sentence,
                at: range
            )
            let inflectionSurface = trimmedWord.isEmpty ? trimmedRuby : trimmedWord
            // Ruby narrower than the word (食 inside token 食べ): the only reading we may emit is the
            // lemma reading minus the lemma's own okurigana (食べる/たべる − べる → た). If that alignment
            // fails, MeCab's kanji-only ruby is safer than a full dictionary reading whose kana would
            // duplicate the okurigana already visible after the ruby range.
            if trimmedRuby != inflectionSurface {
                if lookupExpression.hasPrefix(trimmedRuby),
                   let lemmaTail = Self.kanaSuffixAfterLastKanji(in: lookupExpression),
                   String(lookupExpression.dropFirst(trimmedRuby.count)) == lemmaTail,
                   chosenLemmaReading.hasSuffix(lemmaTail),
                   chosenLemmaReading.count > lemmaTail.count {
                    return String(chosenLemmaReading.dropLast(lemmaTail.count))
                }
                // Kana prefix + kanji (この間 / このあいだ → あいだ on 間).
                if lookupExpression.hasSuffix(trimmedRuby),
                   lookupExpression.count > trimmedRuby.count {
                    let prefix = String(lookupExpression.dropLast(trimmedRuby.count))
                    if !prefix.isEmpty,
                       prefix.allSatisfy(Self.isExtendedKana),
                       chosenLemmaReading.hasPrefix(prefix),
                       chosenLemmaReading.count > prefix.count {
                        return String(chosenLemmaReading.dropFirst(prefix.count))
                    }
                }
                return rubyReading
            }
            if !extendedKana.isEmpty, trimmedRuby == trimmedWord {
                if chosenLemmaReading.hasSuffix(extendedKana),
                   chosenLemmaReading.count > extendedKana.count {
                    return String(chosenLemmaReading.dropLast(extendedKana.count))
                }
                return rubyReading
            }
            let fullReading: String
            if !trimmedWord.isEmpty, trimmedWord != lookupExpression,
               let contextual = Self.contextualReadingFromLemma(
                   surface: trimmedWord,
                   lemmaExpression: lookupExpression,
                   lemmaReading: chosenLemmaReading,
                   tags: topRow.tags
               ) {
                fullReading = contextual
            } else {
                fullReading = chosenLemmaReading
            }
            return Self.readingForKanjiRubyOnly(
                surface: inflectionSurface,
                fullReading: fullReading,
                entry: topRow
            )
        } catch {
            shizenLog("JMDictStore: preferredKanjiRubyReading error: \(error)")
            return rubyReading
        }
    }

    /// Avoid resolving lone kanji ruby against a different headword when the parent token has okurigana
    /// (e.g. 食べましょう → 食 must not map to noun 食/しょく).
    private func furiganaLookupExpression(
        wordSurface: String,
        wordDictionaryForm: String?,
        rubySurface: String,
        range: Range<String.Index>?,
        in sentence: String
    ) -> String? {
        if Self.surfacePrefersIkuOverOkonau(wordSurface, rubySurface: rubySurface, range: range, in: sentence),
           hasExactLexicalMatch(for: "行く") {
            return "行く"
        }

        if !wordSurface.isEmpty, hasExactLexicalMatch(for: wordSurface) {
            if Self.isSingleUnifiedKanjiExpression(wordSurface),
               let form = wordDictionaryForm?.trimmingCharacters(in: .whitespacesAndNewlines),
               !form.isEmpty,
               form != wordSurface,
               hasExactLexicalMatch(for: form) {
                return form
            }
            return wordSurface
        }

        if !wordSurface.isEmpty,
           wordSurface.hasPrefix(rubySurface),
           rubySurface.count < wordSurface.count,
           String(wordSurface.dropFirst(rubySurface.count)).allSatisfy(Self.isExtendedKana),
           let form = wordDictionaryForm?.trimmingCharacters(in: .whitespacesAndNewlines),
           !form.isEmpty,
           hasExactLexicalMatch(for: form) {
            return form
        }

        if Self.shouldRejectSpuriousSingleKanjiTailMatch(trimmed: rubySurface, original: wordSurface) {
            if let form = wordDictionaryForm?.trimmingCharacters(in: .whitespacesAndNewlines),
               !form.isEmpty,
               hasExactLexicalMatch(for: form) {
                return form
            }
            if let lemma = bestLemmaGuessExpression(for: wordSurface) {
                return lemma
            }
            return nil
        }

        if hasExactLexicalMatch(for: rubySurface) {
            return rubySurface
        }

        if !wordSurface.isEmpty, let lemma = bestLemmaGuessExpression(for: wordSurface) {
            return lemma
        }

        return rubySurface
    }

    private func bestLemmaGuessExpression(for surface: String) -> String? {
        openDatabaseIfNeeded()
        guard let dbQueue, !surface.isEmpty else { return nil }
        do {
            return try dbQueue.read { db in
                try bestLemmaGuessExactMatch(in: db, surface: surface, surfaceKana: surface)?.first?.expression
            }
        } catch {
            shizenLog("JMDictStore: bestLemmaGuessExpression error: \(error)")
            return nil
        }
    }

    /// Reading for a run of adjacent MeCab tokens merged into a single JMdict headword
    /// (一+人 → 一人/ひとり). Returns nil when the merged surface is not a headword; keeps
    /// `mecabReading` when the dictionary agrees with it (same ranking as other refinements).
    func compoundMergedReading(
        forSurface surface: String,
        mecabReading: String,
        in sentence: String? = nil,
        at range: Range<String.Index>? = nil
    ) -> String? {
        openDatabaseIfNeeded()
        guard let dbQueue, !surface.isEmpty else { return nil }
        do {
            let rows = try dbQueue.read { db in
                try JMDictEntry.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM entries
                        WHERE expression = ?
                        ORDER BY score DESC, id ASC
                        """,
                    arguments: [surface]
                )
            }
            guard !rows.isEmpty else { return nil }
            // MeCab split this headword (広/ひろ + 背筋/せすじ), so its joined reading is not
            // a reading of the compound. With one dictionary reading there is nothing to
            // weigh: take it even when the word is rare (広背筋 → こうはいきん, score 0).
            let readings = Set(rows.map { $0.displayReading.trimmingCharacters(in: .whitespacesAndNewlines) })
                .subtracting([""])
            if readings.count == 1, let only = readings.first {
                return only
            }
            return Self.preferredReadingAmongAlternates(
                forExpression: surface,
                mecabReading: mecabReading,
                rows: rows,
                in: sentence ?? surface,
                at: range
            )
        } catch {
            shizenLog("JMDictStore: compoundMergedReading error: \(error)")
            return nil
        }
    }

    private static func preferredReadingAmongAlternates(
        forExpression expression: String,
        mecabReading: String,
        rows: [JMDictEntry],
        in sentence: String,
        at range: Range<String.Index>? = nil
    ) -> String {
        var bestScoreByReading: [String: Int] = [:]
        var glossariesByReading: [String: [String]] = [:]
        for row in rows {
            let reading = row.displayReading.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reading.isEmpty else { continue }
            let score = row.score ?? 0
            bestScoreByReading[reading] = max(bestScoreByReading[reading] ?? Int.min, score)
            glossariesByReading[reading, default: []].append(row.glossary)
        }
        guard !bestScoreByReading.isEmpty else { return mecabReading }

        if expression == "辛い" || expression.hasSuffix("辛い") {
            if Self.sentenceHintsTsuraiReading(sentence),
               bestScoreByReading.keys.contains("つらい") {
                return "つらい"
            }
            if bestScoreByReading.keys.contains("からい") {
                return "からい"
            }
        }

        // All callers fetch in score DESC, id ASC order. Keep that order for
        // ties instead of picking from a randomly ordered dictionary.
        let ranked = rows.map { $0.displayReading.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let winner = ranked.first(where: { !$0.isEmpty }), let score = bestScoreByReading[winner]
        else { return mecabReading }
        let top = (key: winner, value: score)

        // Homographs (何色 なにいろ vs なんしょく): never keep a MeCab hybrid that is
        // not a dictionary reading, and do not keep a valid-but-wrong MeCab reading
        // just because it is in JMdict. Default to the highest-scored reading unless
        // the sentence remainder matches another sense (e.g. "how many" + ある).
        if bestScoreByReading.count > 1 {
            // Rendaku suffix rows (取り → どり "-taking") only apply glued to a preceding kanji
            // (段取り). After a particle or kana (盾と弓も取ります) MeCab's unvoiced reading is right.
            if bestScoreByReading[mecabReading] != nil,
               !hasKanjiBefore(expression, in: sentence, at: range),
               Self.isRendakuVariant(top.key, of: mecabReading) {
                return mecabReading
            }
            // Only interrogatives such as 何色 need a quantity vs quality
            // decision. Applying the quality rule to every homograph used to
            // reroll tied readings (取り → とり or どり) on every launch.
            let quantity = glossariesByReading.filter { glossesContainHowMany($0.value) }
            if !quantity.isEmpty {
                let remainder = sentenceRemainder(after: expression, in: sentence, at: range)
                let wantsQuantity = sentenceHintsQuantityReading(remainder)
                if let match = ranked.first(where: { !$0.isEmpty && (quantity[$0] != nil) == wantsQuantity }) {
                    return match
                }
            }
            return top.key
        }

        // MeCab reading absent from JMdict (一人 → いちにん / ひとり): take the
        // dictionary reading only when it is actually popular. A score-0 hapax
        // (初め/ぞめ) must not overwrite MeCab's はじめ.
        guard let mecabScore = bestScoreByReading[mecabReading] else {
            return top.value >= Self.minimumDictionaryOverrideScore ? top.key : mecabReading
        }
        if top.key != mecabReading, top.value >= mecabScore + Self.minimumDictionaryOverrideScore {
            return top.key
        }
        return mecabReading
    }

    /// True when `voiced` is `plain` with only its first kana voiced (とり → どり).
    private static func isRendakuVariant(_ voiced: String, of plain: String) -> Bool {
        guard voiced != plain, voiced.count == plain.count else { return false }
        let stripped = String(voiced.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value != 0x3099 })
        let plainStripped = String(plain.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value != 0x3099 })
        return stripped != voiced && plainStripped == plain && stripped == plain && voiced.dropFirst() == plain.dropFirst()
    }

    /// Whether the character right before `expression` in the sentence is a kanji.
    private static func hasKanjiBefore(
        _ expression: String,
        in sentence: String,
        at range: Range<String.Index>?
    ) -> Bool {
        let start: String.Index
        if let range, range.upperBound <= sentence.endIndex, sentence[range].hasPrefix(String(expression.prefix(1))) {
            start = range.lowerBound
        } else if let found = sentence.range(of: expression) {
            start = found.lowerBound
        } else {
            return false
        }
        guard start > sentence.startIndex else { return false }
        let previous = sentence[sentence.index(before: start)]
        return previous.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || $0.value == 0x3005 }
    }

    private static func sentenceRemainder(
        after expression: String,
        in sentence: String,
        at range: Range<String.Index>?
    ) -> String {
        if let range, range.upperBound <= sentence.endIndex, sentence[range] == expression {
            return String(sentence[range.upperBound...])
        }
        if let found = sentence.range(of: expression) {
            return String(sentence[found.upperBound...])
        }
        return ""
    }

    private static let existencePredicatePrefixes = [
        "あります", "ある", "います", "いる", "あった", "いた",
    ]

    /// Quantity interrogatives (何色 なんしょく "how many colours") follow ある / いる.
    private static func sentenceHintsQuantityReading(_ remainder: String) -> Bool {
        var text = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = text.first, "がはもを".contains(first) {
            text = String(text.dropFirst())
        }
        return existencePredicatePrefixes.contains(where: { text.hasPrefix($0) })
    }

    private static func glossesContainHowMany(_ glosses: [String]) -> Bool {
        glosses.contains { $0.localizedCaseInsensitiveContains("how many") }
    }

    private static func jmdictSQLiteURL() -> URL? {
        if let url = Bundle.main.url(forResource: "jmdict", withExtension: "sqlite") {
            return url
        }
        // SPM tests symlink this file; resolve so sqlite is found next to shizen/Dictionary/.
        let fromSource = URL(fileURLWithPath: #filePath)
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("jmdict.sqlite")
        if FileManager.default.fileExists(atPath: fromSource.path) {
            return fromSource
        }
        return nil
    }

    /// Score gap / floor used when JMdict may override MeCab (ひとり vs いちにん).
    private static let minimumDictionaryOverrideScore = 1000

    private static let tsuraiContextSubstrings = [
        "思い出", "世知", "別れ", "運命", "経験", "人生", "状況", "時期", "厳しい", "つらい",
    ]

    private static let oclockNumericScalars: CharacterSet = {
        var set = CharacterSet(charactersIn: "0123456789")
        set.insert(charactersIn: "０１２３４５６７８９")
        set.insert(charactersIn: "〇零一二三四五六七八九十百千万")
        return set
    }()

    private static func sentenceHintsTsuraiReading(_ sentence: String) -> Bool {
        tsuraiContextSubstrings.contains(where: sentence.contains)
    }

    /// MeCab/IPADic often reads clock-hour 時 as とき; after a numeral it should be じ (三時 → さんじ).
    private static func correctOclockRubyReading(
        rubySurface: String,
        rubyReading: String,
        range: Range<String.Index>?,
        in sentence: String
    ) -> String? {
        if rubySurface == "時" {
            guard isOclockJiContext(in: sentence, at: range) else { return nil }
            return "じ"
        }

        guard rubySurface.count > 1, rubySurface.hasSuffix("時") else { return nil }
        let numericPrefix = String(rubySurface.dropLast())
        guard isNumericTimePrefix(numericPrefix), !numericPrefix.hasPrefix("何") else { return nil }
        return oclockJiReading(from: rubyReading)
    }

    /// Prefixes after 方 that favor direction/comparison ほう over person-honorific かた.
    private static let houReadingAfterKataCues = [
        "がいい", "が良い", "がよい", "がよか", "が良かっ", "が良さ",
        "へ", "へと", "向き",
    ]

    /// Prefixes after 〜の方 that confidently mark honorific person かた.
    private static let kataReadingAfterNoCues = [
        "です", "だ", "でござ", "でした", "だった",
        "も", "を", "と", "から", "まで", "ね", "よ", "わ", "さ",
        "、", "。", "！", "？", "!", "?", "\n",
        "が来", "がいら", "がおっしゃ", "が言", "が教え",
    ]

    /// MeCab/IPADic defaults lone 方 to ほう; honorific person 〜の方 should be かた
    /// (転勤の方) unless comparison/direction cues favor ほう (の方がいい, 右の方へ, より〜の方).
    private static func correctKataHouRubyReading(
        rubySurface: String,
        rubyReading: String,
        range: Range<String.Index>?,
        in sentence: String
    ) -> String? {
        guard rubySurface == "方" else { return nil }
        if rubyReading == "かた" || rubyReading == "がた" { return nil }
        guard let range, range.lowerBound > sentence.startIndex else { return nil }
        let before = sentence[sentence.index(before: range.lowerBound)]
        guard before == "の" else { return nil }

        let after = String(sentence[range.upperBound...])
        if houReadingAfterKataCues.contains(where: { after.hasPrefix($0) }) {
            return nil
        }
        if sentence[sentence.startIndex..<range.lowerBound].contains("より") {
            return nil
        }
        if after.isEmpty || kataReadingAfterNoCues.contains(where: { after.hasPrefix($0) }) {
            return "かた"
        }
        return nil
    }

    /// IPADic tags lone 今 before a noun as the prefix コン (今シーズン, 今大会), which also
    /// catches everyday いま before a verb noun (今帰り, 今出かけ). Keep こん only before
    /// katakana or a kanji compound; anything else is いま.
    private static func correctImaKonRubyReading(
        rubySurface: String,
        rubyReading: String,
        range: Range<String.Index>?,
        in sentence: String
    ) -> String? {
        guard rubySurface == "今", rubyReading == "こん", let range else { return nil }
        let after = sentence[range.upperBound...]
        guard let next = after.first else { return "いま" }
        if next.unicodeScalars.allSatisfy({ (0x30A0...0x30FF).contains($0.value) }) {
            return nil
        }
        if isKanjiCharacter(next), next != "何",
           let second = after.dropFirst().first, isKanjiCharacter(second) {
            return nil
        }
        return "いま"
    }

    /// Prefixes after lone 間 that mark ま (間に合う, 間違い), not あいだ.
    private static let maReadingAfterAidaCues = [
        "に合", "にあう", "にあわ", "にあっ", "にあえ", "にあお", "にあい",
        "違",
    ]

    /// Kanji that commonly leave a leftover 間 token with on-yomi かん
    /// when a compound failed to merge (時+間, 年+間).
    private static let kanReadingBeforeAidaCues: Set<Character> = [
        "時", "年", "週", "月", "日", "人", "空", "期", "瞬", "世", "区", "分",
    ]

    /// MeCab/IPADic defaults lone 間 to on-yomi かん. Standalone noun usage
    /// is あいだ (この間, 間に). Keep ま for 間に合う / 間違い. Compounds
    /// (時間, 間に合う as one token) keep MeCab/JMdict via `wordSurface`.
    private static func correctAidaKanRubyReading(
        wordSurface: String,
        rubySurface: String,
        rubyReading: String,
        range: Range<String.Index>?,
        in sentence: String
    ) -> String? {
        guard rubySurface == "間", wordSurface == "間" else { return nil }
        if rubyReading == "あいだ" || rubyReading == "ま" { return nil }

        if let range {
            let after = String(sentence[range.upperBound...])
            if maReadingAfterAidaCues.contains(where: { after.hasPrefix($0) }) {
                return "ま"
            }
            if range.lowerBound > sentence.startIndex {
                let before = sentence[sentence.index(before: range.lowerBound)]
                if kanReadingBeforeAidaCues.contains(before) {
                    return nil
                }
            }
        }

        guard rubyReading == "かん" else { return nil }
        return "あいだ"
    }

    /// Casual てみる / ちゃう after 行って is 行く. MeCab/IPADic defaults that
    /// te-form to 行う (newspaper おこなう), which shows おこな over 行ってみたい.
    private static let ikuAfterTeCues = [
        "みたい", "みる", "みよう", "みた", "みて", "みます", "みました", "みない",
        "ちゃう", "ちゃった", "ちゃって",
    ]

    private static let ikuSurfacePrefixes = [
        "行ってみ", "行っちゃう", "行っちゃっ",
    ]

    private static func correctIkuOkonauRubyReading(
        wordSurface: String,
        wordReading: String,
        wordDictionaryForm: String?,
        rubySurface: String,
        rubyReading: String,
        range: Range<String.Index>?,
        in sentence: String
    ) -> String? {
        guard rubySurface == "行" || rubySurface.hasPrefix("行") else { return nil }
        let looksOkonau = rubyReading.hasPrefix("おこな")
            || wordReading.hasPrefix("おこな")
            || wordDictionaryForm == "行う"
            || wordDictionaryForm == "行なう"
        guard looksOkonau else { return nil }
        guard surfacePrefersIkuOverOkonau(
            wordSurface,
            rubySurface: rubySurface,
            range: range,
            in: sentence
        ) else { return nil }

        if rubySurface == "行" { return "い" }
        if rubySurface == "行っ" { return "いっ" }
        if rubySurface == "行って" { return "いって" }
        if rubySurface.hasPrefix("行") {
            return "い" + String(rubySurface.dropFirst())
        }
        return "い"
    }

    private static func surfacePrefersIkuOverOkonau(
        _ surface: String,
        rubySurface: String? = nil,
        range: Range<String.Index>? = nil,
        in sentence: String? = nil
    ) -> Bool {
        if ikuSurfacePrefixes.contains(where: { surface.hasPrefix($0) }) {
            return true
        }
        if isGeminateIkuForm(surface, rubySurface: rubySurface, range: range, in: sentence) {
            return true
        }
        if let sentence, !sentence.isEmpty {
            let window: String
            if let range, range.lowerBound < sentence.endIndex {
                window = String(sentence[range.lowerBound...])
            } else if let start = sentence.range(of: surface)?.lowerBound {
                window = String(sentence[start...])
            } else {
                window = sentence
            }
            if ikuSurfacePrefixes.contains(where: { window.hasPrefix($0) }) {
                return true
            }
            if let range, range.lowerBound < sentence.endIndex {
                let after = String(sentence[range.upperBound...])
                if ikuAfterTeCues.contains(where: { after.hasPrefix($0) || after.hasPrefix("て" + $0) }) {
                    return rubySurface == "行" || surface.hasPrefix("行")
                }
            }
            var searchStart = sentence.startIndex
            while let found = sentence.range(of: surface, range: searchStart..<sentence.endIndex) {
                let after = String(sentence[found.upperBound...])
                if ikuAfterTeCues.contains(where: { after.hasPrefix($0) || after.hasPrefix("て" + $0) }) {
                    return true
                }
                searchStart = found.upperBound
            }
        }
        return false
    }

    /// 行って / 行った / 行っちゃう are spelled the same for 行く and 行う.
    /// Conversation means 行く; 行う takes an object (会議を行って), so only を keeps おこな.
    private static func isGeminateIkuForm(
        _ surface: String,
        rubySurface: String?,
        range: Range<String.Index>?,
        in sentence: String?
    ) -> Bool {
        let startsWithIku = surface.hasPrefix("行") || (rubySurface?.hasPrefix("行") ?? false)
        guard startsWithIku else { return false }

        let start: String.Index?
        if let sentence, let range, range.lowerBound < sentence.endIndex {
            start = range.lowerBound
        } else if let sentence {
            start = sentence.range(of: surface)?.lowerBound
        } else {
            start = nil
        }

        guard let sentence, let start else {
            return surface.hasPrefix("行っ")
        }
        guard sentence[start...].hasPrefix("行っ") else { return false }
        if start > sentence.startIndex,
           sentence[sentence.index(before: start)] == "を" {
            return false
        }
        return true
    }

    private static func isOclockJiContext(in sentence: String, at range: Range<String.Index>?) -> Bool {
        guard let range, range.lowerBound > sentence.startIndex else { return false }
        let before = sentence[sentence.index(before: range.lowerBound)]
        if before == "何" { return false }
        return isNumericTimeCharacter(before)
    }

    private static func isNumericTimePrefix(_ prefix: String) -> Bool {
        guard !prefix.isEmpty else { return false }
        return prefix.allSatisfy(isNumericTimeCharacter)
    }

    private static func isNumericTimeCharacter(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { oclockNumericScalars.contains($0) }
    }

    private static func oclockJiReading(from reading: String) -> String {
        if reading.hasSuffix("とき") {
            return String(reading.dropLast(2)) + "じ"
        }
        if reading.hasSuffix("どき") {
            return String(reading.dropLast(2)) + "じ"
        }
        return reading
    }

    /// Full hiragana for the tapped surface (e.g. 探してます → さがしてます), including okurigana.
    func inflectedReadingForSurface(_ surface: String, matching entry: JMDictEntry) -> String {
        let expr = entry.expression
        let reading = entry.displayReading.trimmingCharacters(in: .whitespacesAndNewlines)
        if surface == expr { return reading }
        // ご期待 resolved to 期待: the entry's reading lacks the prefix the learner sees.
        // 御 is left alone, since it reads お or ご depending on the word.
        if let split = Self.honorificPrefixSplit(surface), split.stem == expr,
           split.prefix != "御", !reading.isEmpty {
            return split.prefix + reading
        }
        if let ctx = Self.contextualReadingFromLemma(
            surface: surface,
            lemmaExpression: expr,
            lemmaReading: reading,
            tags: entry.tags
        ) {
            return ctx
        }
        return reading
    }

    /// Hiragana aligned with **kanji only** (ruby-style): drops kana already written as okurigana on `surface`
    /// (e.g. 歩いて → **ある**, not あるいて).
    func readingForSurface(_ surface: String, matching entry: JMDictEntry) -> String {
        let contextual = inflectedReadingForSurface(surface, matching: entry)
        return Self.readingForKanjiRubyOnly(surface: surface, fullReading: contextual, entry: entry)
    }

    /// Full kana for romaji / speech. Prefers the inflected dictionary reading, then furigana expansion.
    func kanaReadingForDisplay(
        surface: String,
        matching entry: JMDictEntry?,
        inSentence sentence: String? = nil
    ) -> String {
        let trimmedSurface = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedSentence.isEmpty, trimmedSentence != trimmedSurface,
           trimmedSentence.contains(trimmedSurface) {
            let fromSentence = JapaneseTokenizer.hiraganaReading(
                for: trimmedSurface,
                inSentence: trimmedSentence
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !fromSentence.isEmpty, !Self.containsKanji(fromSentence) {
                return fromSentence
            }
        }

        let chosen = sentencePreferredEntry(
            surface: trimmedSurface,
            matching: entry,
            in: trimmedSentence
        ) ?? entry
        let yomi = chosen
            .map { inflectedReadingForSurface(trimmedSurface, matching: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
            ?? ""
        if !yomi.isEmpty, !Self.containsKanji(yomi) {
            return yomi
        }
        let fromFurigana = JapaneseTokenizer.hiraganaReading(
            for: trimmedSurface,
            inSentence: trimmedSentence.isEmpty ? nil : trimmedSentence
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if !fromFurigana.isEmpty, !Self.containsKanji(fromFurigana) {
            return fromFurigana
        }
        return yomi.isEmpty ? trimmedSurface : yomi
    }

    func romajiForDisplay(
        surface: String,
        matching entry: JMDictEntry?,
        inSentence sentence: String? = nil
    ) -> String {
        HiraganaRomaji.romanize(
            kanaReadingForDisplay(surface: surface, matching: entry, inSentence: sentence)
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Among homograph rows, the entry whose reading fits `sentence` (same picker as furigana).
    private func sentencePreferredEntry(
        surface: String,
        matching entry: JMDictEntry?,
        in sentence: String
    ) -> JMDictEntry? {
        guard !sentence.isEmpty else { return nil }
        let expression = (entry?.expression ?? surface).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty else { return nil }
        let rows = entries(matchingExpression: expression)
        guard rows.count > 1 else { return nil }
        let readings = Set(rows.map { $0.displayReading.trimmingCharacters(in: .whitespacesAndNewlines) })
            .subtracting([""])
        guard readings.count > 1 else { return nil }
        let mecab = entry.map { $0.displayReading.trimmingCharacters(in: .whitespacesAndNewlines) }
            ?? JapaneseTokenizer.hiraganaReading(for: surface)
        let chosen = Self.preferredReadingAmongAlternates(
            forExpression: expression,
            mecabReading: mecab,
            rows: rows,
            in: sentence
        )
        return rows.first {
            $0.displayReading.trimmingCharacters(in: .whitespacesAndNewlines) == chosen
        }
    }

    private static func containsKanji(_ text: String) -> Bool {
        text.contains { character in
            character.unicodeScalars.contains { scalar in
                let value = scalar.value
                return (0x3400...0x4DBF).contains(value) || (0x4E00...0x9FFF).contains(value)
            }
        }
    }

    /// Longest-first endings we can drop from **both** surface and reading together (ます / て) before okurigana trimming.
    private static let rubyParallelInflectionSuffixes: [String] = [
        "ませんでした",
        "ましょう",
        "ました",
        "ません",
        "ます",
        "いで",
        "いて",
        "って",
        "んで",
        "くなかった",
        "くなくて",
        "くなければ",
        "くなくても",
        "くない",
        "かったら",
        "ければ",
        "けりゃ",
        "くても",
        "かった",
        "くて",
        "よう",
        "ろう",
        "もう",
        "ぼう",
        "のう",
        "とう",
        "そう",
        "ごう",
        "こう",
        "おう",
        "て",
        "だ",
    ]

    /// Strip a trailing kana suffix shared by `surface` and `fullReading` so the subtitle only covers readings for **kanji**:
    /// removes inflection first; then trims okurigana that is either a strict prefix of the lemma tail (食べ/べる → た)
    /// or the godan **連用形** kana already shown after the kanji (行く → **行**き +… → reading line **い**, not **いき**).
    private static func readingForKanjiRubyOnly(surface: String, fullReading: String, entry: JMDictEntry) -> String {
        let (s, r) = stripSharedInflectionSuffix(surface: surface, reading: fullReading)
        let kanjiCount = s.filter { isKanjiCharacter($0) }.count
        guard kanjiCount == 1,
              let oku = okuriganaAfterOnlyKanjiBlock(surface: s),
              !oku.isEmpty,
              r.hasSuffix(oku),
              let lemmaTail = kanaSuffixAfterLastKanji(in: entry.expression),
              shouldStripSurfaceOkuriganaFromReading(
                  oku: oku,
                  stemReading: r,
                  lemmaExpression: entry.expression,
                  lemmaKanaTail: lemmaTail,
                  tags: entry.tags
              )
        else {
            return r
        }
        return String(r.dropLast(oku.count))
    }

    private static func shouldStripSurfaceOkuriganaFromReading(
        oku: String,
        stemReading: String,
        lemmaExpression: String,
        lemmaKanaTail: String,
        tags: String?
    ) -> Bool {
        guard stemReading.hasSuffix(oku), let lemmaExprLast = lemmaExpression.last else { return false }

        // e.g. 行き (n.): surface tail equals lemma tail — keep full いき.
        if oku == lemmaKanaTail {
            return false
        }

        if lemmaKanaTail.hasPrefix(oku), oku.count < lemmaKanaTail.count {
            return true
        }

        guard oku.count == 1, let o = oku.first else { return false }
        if isIchidanVerbTag(tags), lemmaExprLast == "る" {
            return false
        }
        if let stemK = godanRenyoOkuriganaKana(dictionaryFinalKana: lemmaExprLast), o == stemK {
            return true
        }
        // i-adjective 連用形: 高い → 高**く**, 暑い → 暑**く**
        if o == "く", lemmaExprLast == "い" {
            return true
        }
        return false
    }

    /// Godan dictionary-final kana → 連用形 kana often spelled immediately after the kanji (行く → 行**き**).
    private static func godanRenyoOkuriganaKana(dictionaryFinalKana: Character) -> Character? {
        let map: [Character: Character] = [
            "く": "き", "ぐ": "ぎ", "す": "し", "つ": "ち", "ぬ": "に", "ぶ": "び", "む": "み", "る": "り", "う": "い",
        ]
        return map[dictionaryFinalKana]
    }

    private static func stripSharedInflectionSuffix(surface: String, reading: String) -> (String, String) {
        guard surface.unicodeScalars.contains(where: isKanjiOrIterationMark) else {
            return (surface, reading)
        }
        for suf in rubyParallelInflectionSuffixes {
            guard suf.count < surface.count,
                  surface.hasSuffix(suf),
                  reading.hasSuffix(suf),
                  String(surface.dropLast(suf.count)).unicodeScalars.contains(where: isKanjiOrIterationMark)
            else { continue }
            return (String(surface.dropLast(suf.count)), String(reading.dropLast(suf.count)))
        }
        return (surface, reading)
    }

    /// Kana in `expression` written after its last kanji (e.g. 食べる → べる, 行く → く).
    private static func kanaSuffixAfterLastKanji(in expression: String) -> String? {
        var j = expression.endIndex
        while j > expression.startIndex {
            let p = expression.index(before: j)
            if isKanjiCharacter(expression[p]) {
                let after = String(expression[expression.index(after: p)..<expression.endIndex])
                guard !after.isEmpty, after.allSatisfy(isExtendedKana) else { return nil }
                return after
            }
            j = p
        }
        return nil
    }

    /// Kana written after the last kanji (e.g. 歩**いて**), only when the surface has no other kanji to the right of the first kanji block.
    private static func okuriganaAfterOnlyKanjiBlock(surface: String) -> String? {
        var j = surface.endIndex
        while j > surface.startIndex {
            let p = surface.index(before: j)
            let ch = surface[p]
            if isKanjiCharacter(ch) {
                let after = String(surface[surface.index(after: p)..<surface.endIndex])
                guard !after.isEmpty, after.allSatisfy(isExtendedKana) else { return nil }
                return after
            }
            j = p
        }
        return nil
    }

    private static func isKanjiCharacter(_ c: Character) -> Bool {
        c.unicodeScalars.contains(where: isKanjiOrIterationMark)
    }

    /// Every character is hiragana or katakana. Kanji, Latin, and punctuation are not.
    private static func isKanaOnly(_ surface: String) -> Bool {
        let trimmed = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.allSatisfy(isExtendedKana)
    }

    private static func isExtendedKana(_ c: Character) -> Bool {
        for s in c.unicodeScalars {
            let v = s.value
            if (0x3040...0x309F).contains(v) { return true }
            if (0x30A0...0x30FF).contains(v) { return true }
            if (0xFF66...0xFF9D).contains(v) { return true }
            if v == 0x30FC { return true }
        }
        return false
    }

    private static func isKanjiOrIterationMark(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) || v == 0x3005
    }

    private static func contextualReadingFromLemma(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        // 来る changes its stem (き / こ / く). The rules below treat it as a godan る verb
        // and read 来ました as くりました, or miss 来た and fall back to くる.
        if ConjugationForm.wordClass(lemma: lemmaExpression, tags: tags) == .kuru,
           let kuru = ConjugationForm.reading(
            surface: surface,
            lemma: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
           ) {
            return kuru
        }
        // A kana form of this lemma reads as written (しちゃった of 為る, not すった).
        if !containsKanji(surface),
           ConjugationForm.identify(
            surface: surface,
            lemma: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
           ) != nil {
            return surface
        }
        // 食べちゃった / 座っちゃだめ: read the te-form, then put the ending back.
        if let split = teAuxiliarySplit(surface, allowBareCha: true),
           let teReading = contextualReadingFromLemma(
            surface: split.teForm,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
           ) {
            let tail = split.tail
                .replacingOccurrences(of: "駄目", with: "だめ")
                .replacingOccurrences(of: "ダメ", with: "だめ")
            return (split.replacesTe ? String(teReading.dropLast()) : teReading) + tail
        }
        if let progressive = progressiveReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) {
            return progressive
        }
        if let teMiru = teMiruReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) {
            return teMiru
        }
        if let voice = voiceReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) {
            return voice
        }

        // 探してます / 読んでました: te-form + ます contraction of ている / でいる.
        let masuFamilySuffixes = ["ませんでした", "ましょう", "ました", "ません", "ます"]
        for suffix in masuFamilySuffixes {
            guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
            let stem = String(surface.dropLast(suffix.count))
            guard stem.hasSuffix("て") || stem.hasSuffix("で"),
                  let teReading = conjunctiveReading(
                    surface: stem,
                    lemmaExpression: lemmaExpression,
                    lemmaReading: lemmaReading,
                    tags: tags
                  )
            else { continue }
            return teReading + suffix
        }

        if surface.hasSuffix("ましょう"), surface.count > 4,
           let stem = stemReadingForMasuForms(lemmaExpression: lemmaExpression, lemmaReading: lemmaReading, tags: tags) {
            return stem + "ましょう"
        }
        if surface.hasSuffix("ました"), surface.count > 3,
           let stem = stemReadingForMasuForms(lemmaExpression: lemmaExpression, lemmaReading: lemmaReading, tags: tags) {
            return stem + "ました"
        }
        if surface.hasSuffix("ません"), !surface.hasSuffix("ませんでした"), surface.count > 3,
           let stem = stemReadingForMasuForms(lemmaExpression: lemmaExpression, lemmaReading: lemmaReading, tags: tags) {
            return stem + "ません"
        }
        if surface.hasSuffix("ます"), !surface.hasSuffix("ました"), surface.count > 2,
           let stem = stemReadingForMasuForms(lemmaExpression: lemmaExpression, lemmaReading: lemmaReading, tags: tags) {
            return stem + "ます"
        }
        if let conjunctive = conjunctiveReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) {
            return conjunctive
        }
        if (surface.hasSuffix("てる") || surface.hasSuffix("でる")), surface.count > 2,
           let teReading = conjunctiveReading(
            surface: String(surface.dropLast()),
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
           ) {
            return teReading + "る"
        }
        if (surface.hasSuffix("てた") || surface.hasSuffix("でた")), surface.count > 2,
           let teReading = conjunctiveReading(
            surface: String(surface.dropLast()),
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
           ) {
            return teReading + "た"
        }
        if let continuative = continuativeAuxiliaryReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) {
            return continuative
        }
        if let renyo = renyoStemReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) {
            return renyo
        }
        if let negative = verbNegativeReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) {
            return negative
        }
        if let adjReading = iAdjectiveInflectedReading(
            surface: surface,
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading
        ) {
            return adjReading
        }
        if surface.hasSuffix("よう"), surface.count > 2,
           lemmaExpression.hasSuffix("る"),
           lemmaReading.hasSuffix("る"),
           isIchidanRuLemma(lemmaExpression: lemmaExpression, tags: tags) {
            return String(lemmaReading.dropLast()) + "よう"
        }
        if surface.hasSuffix("う"), surface.count > 2,
           let volitional = godanVolitionalReading(surface: surface, lemmaExpression: lemmaExpression, lemmaReading: lemmaReading) {
            return volitional
        }
        return nil
    }

    /// 探しています / 飲んでいる: te-form + いる / います.
    private static func progressiveReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        for auxiliary in progressiveAuxiliaries {
            for te in ["て", "で"] {
                let suffix = te + auxiliary
                guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
                let teSurface = String(surface.dropLast(auxiliary.count))
                guard let teReading = conjunctiveReading(
                    surface: teSurface,
                    lemmaExpression: lemmaExpression,
                    lemmaReading: lemmaReading,
                    tags: tags
                ) else { continue }
                return teReading + auxiliary
            }
        }
        return nil
    }

    /// Longest-first auxiliaries after て/で (います before た/る). The おる rows are the
    /// humble progressive (向かっております → 向かう).
    private static let progressiveAuxiliaries: [String] = [
        "いませんでした",
        "いました",
        "いません",
        "います",
        "いない",
        "いた",
        "いる",
        "おりませんでした",
        "おりました",
        "おりません",
        "おります",
        "おった",
        "おり",
        "おる",
    ]

    // MARK: - てしまう / ちゃう / ちゃ

    /// Endings kept after the te-form (食べて|しまった).
    private static let shimauEndings: [String] = [
        "しまいませんでした", "しまいました", "しまいません", "しまいます",
        "しまったら", "しまった", "しまって", "しまわない", "しまおう", "しまえば", "しまう", "しまい",
    ]
    /// What follows ちゃ / じゃ when it is てしまう (食べちゃった, 死んじゃう).
    private static let chauTails: [String] = [
        "いませんでした", "いました", "いません", "います",
        "ったら", "った", "って", "わない", "おう", "えば", "う",
    ]
    /// What follows ちゃ / じゃ when it is ては: "must not" (やっちゃだめ, 読んじゃいけない).
    private static let prohibitionTails: [String] = ["いけません", "いけない", "いかん", "だめ", "ダメ", "駄目"]

    /// Splits a てしまう / ちゃう / ちゃ form into its te-form and the rest:
    /// 食べてしまった → (食べて, しまった), 座っちゃだめ → (座って, ちゃだめ), 死んじゃう → (死んで, じゃう).
    /// `replacesTe`: the tail swallows the te-form's て / で (ちゃ = ては, ちゃう = てしまう).
    /// Bare ちゃ / じゃ (座っちゃ) only with `allowBareCha`: めっちゃ and おもちゃ are words,
    /// so callers try that after an exact match has missed.
    private static func teAuxiliarySplit(
        _ surface: String,
        allowBareCha: Bool
    ) -> (teForm: String, tail: String, replacesTe: Bool)? {
        for ending in shimauEndings where surface.hasSuffix(ending) {
            let te = String(surface.dropLast(ending.count))
            guard te.count > 1, te.hasSuffix("て") || te.hasSuffix("で") else { continue }
            return (te, ending, false)
        }
        for (contracted, teKana) in [("ちゃ", "て"), ("じゃ", "で")] {
            var endings = chauTails.map { contracted + $0 } + prohibitionTails.map { contracted + $0 }
            if allowBareCha { endings.append(contracted) }
            for ending in endings where surface.hasSuffix(ending) {
                let stem = String(surface.dropLast(ending.count))
                guard !stem.isEmpty else { continue }
                // で only follows ん or い (読んで, 泳いで); これじゃ / そうじゃ are not verbs.
                if teKana == "で", !(stem.hasSuffix("ん") || stem.hasSuffix("い")) { continue }
                return (stem + teKana, ending, true)
            }
        }
        return nil
    }

    /// 行ってみたい / 食べてみる: てみる "try doing".
    private static let teMiruAuxiliaries: [String] = [
        "てみませんでした",
        "でみませんでした",
        "てみました",
        "でみました",
        "てみません",
        "でみません",
        "てみます",
        "でみます",
        "てみたい",
        "でみたい",
        "てみよう",
        "でみよう",
        "てみない",
        "でみない",
        "てみた",
        "でみた",
        "てみて",
        "でみて",
        "てみる",
        "でみる",
    ]

    private static func teMiruReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        for auxiliary in teMiruAuxiliaries {
            guard surface.hasSuffix(auxiliary), surface.count > auxiliary.count else { continue }
            let afterTe = String(auxiliary.dropFirst())
            let teSurface = String(surface.dropLast(afterTe.count))
            guard let teReading = conjunctiveReading(
                surface: teSurface,
                lemmaExpression: lemmaExpression,
                lemmaReading: lemmaReading,
                tags: tags
            ) else { continue }
            return teReading + afterTe
        }
        return nil
    }

    /// Longest-first られる / れる (passive/potential) including a following negative.
    private static let ichidanVoiceSuffixes: [String] = [
        "られなくちゃいけない",
        "られなきゃいけない",
        "られなければ",
        "られなかった",
        "られなくて",
        "られない",
        "られました",
        "られます",
        "られよう",
        "られて",
        "られた",
        "られる",
        "られ",
    ]

    private static let godanVoiceSuffixes: [String] = [
        "れなくちゃいけない",
        "れなきゃいけない",
        "れなければ",
        "れなかった",
        "れなくて",
        "れない",
        "れました",
        "れます",
        "れよう",
        "れて",
        "れた",
        "れる",
        "れ",
    ]

    /// 立てられなくて / たてる → たてられなくて; 書かれなくて / かく → かかれなくて.
    private static func voiceReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        for suffix in ichidanVoiceSuffixes {
            guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
            let stem = String(surface.dropLast(suffix.count))
            guard lemmaExpression.hasSuffix("る"),
                  lemmaReading.hasSuffix("る"),
                  isIchidanRuLemma(lemmaExpression: lemmaExpression, tags: tags),
                  (stem + "る" == lemmaExpression || stem + "る" == lemmaReading)
            else { continue }
            return String(lemmaReading.dropLast()) + suffix
        }

        for suffix in godanVoiceSuffixes {
            guard surface.hasSuffix(suffix),
                  surface.count > suffix.count,
                  !surface.hasSuffix("ら" + suffix)
            else { continue }
            let aStem = String(surface.dropLast(suffix.count))
            guard let expectedA = godanAStemReading(fromDictionaryReading: lemmaReading) else { continue }
            let lemmaKanjiStem = String(lemmaExpression.dropLast())
            let matchesSurface = aStem == expectedA
                || aStem == lemmaKanjiStem + String(expectedA.suffix(1))
            guard matchesSurface else { continue }
            return expectedA + suffix
        }
        return nil
    }

    /// Te / ta reading from a dictionary lemma (探して / さがす → さがして, 探した → さがした).
    private static func conjunctiveReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        let iku = isIkuLemma(lemmaExpression: lemmaExpression, lemmaReading: lemmaReading)

        if surface.hasSuffix("いて"), !iku, lemmaExpression.hasSuffix("く"), lemmaReading.hasSuffix("く") {
            return String(lemmaReading.dropLast()) + "いて"
        }
        if surface.hasSuffix("いた"),
           !surface.hasSuffix("ました"),
           !iku,
           lemmaExpression.hasSuffix("く"),
           lemmaReading.hasSuffix("く") {
            return String(lemmaReading.dropLast()) + "いた"
        }
        if surface.hasSuffix("いで"), lemmaExpression.hasSuffix("ぐ"), lemmaReading.hasSuffix("ぐ") {
            return String(lemmaReading.dropLast()) + "いで"
        }
        if surface.hasSuffix("いだ"), lemmaExpression.hasSuffix("ぐ"), lemmaReading.hasSuffix("ぐ") {
            return String(lemmaReading.dropLast()) + "いだ"
        }
        if surface.hasSuffix("って") || surface.hasSuffix("った") {
            let ending = surface.hasSuffix("って") ? "って" : "った"
            if iku, lemmaReading.hasSuffix("く") {
                return String(lemmaReading.dropLast()) + ending
            }
            if lemmaReading.count >= 2, let last = lemmaExpression.last, "うつる".contains(last) {
                return String(lemmaReading.dropLast()) + ending
            }
        }
        if surface.hasSuffix("んで") || surface.hasSuffix("んだ") {
            let ending = surface.hasSuffix("んで") ? "んで" : "んだ"
            if lemmaExpression.count >= 2, let last = lemmaExpression.last, "むぶぬ".contains(last) {
                return String(lemmaReading.dropLast()) + ending
            }
        }
        if surface.hasSuffix("して") || (surface.hasSuffix("した") && !surface.hasSuffix("ました")) {
            let ending = surface.hasSuffix("して") ? "して" : "した"
            if lemmaExpression.hasSuffix("する"), lemmaReading.hasSuffix("する") {
                return String(lemmaReading.dropLast(2)) + ending
            }
            if lemmaExpression.hasSuffix("す"), !lemmaExpression.hasSuffix("する"), lemmaReading.hasSuffix("す") {
                return String(lemmaReading.dropLast()) + ending
            }
        }
        if (surface.hasSuffix("て") || surface.hasSuffix("た")),
           surface.count > 1,
           !surface.hasSuffix("いて"),
           !surface.hasSuffix("って"),
           !surface.hasSuffix("んで"),
           !surface.hasSuffix("して"),
           !surface.hasSuffix("いで"),
           !surface.hasSuffix("くて"),
           !surface.hasSuffix("ぐて"),
           !surface.hasSuffix("いた"),
           !surface.hasSuffix("った"),
           !surface.hasSuffix("んだ"),
           !surface.hasSuffix("した"),
           lemmaExpression.hasSuffix("る"),
           lemmaReading.hasSuffix("る"),
           isIchidanRuLemma(lemmaExpression: lemmaExpression, tags: tags) {
            let ending = surface.hasSuffix("て") ? "て" : "た"
            return String(lemmaReading.dropLast()) + ending
        }
        return nil
    }

    private static func isIkuLemma(lemmaExpression: String, lemmaReading: String) -> Bool {
        lemmaExpression == "行く" || lemmaExpression == "いく" || lemmaReading == "いく"
    }

    /// 探さない / さがす → さがさない.
    private static func verbNegativeReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        if iAdjectiveLemmaCandidate(surface: surface) != nil { return nil }
        guard let suffix = verbNegativeSuffixes.first(where: {
            surface.hasSuffix($0) && surface.count > $0.count
        }) else { return nil }
        guard let stem = negativeStemReading(
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) else { return nil }
        return stem + suffix
    }

    private static let verbNegativeSuffixes: [String] = [
        "なくちゃいけない",
        "なきゃいけない",
        "なくちゃ",
        "なきゃ",
        "なければ",
        "なかった",
        "なくて",
        "ない",
    ]

    private static func negativeStemReading(
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        if lemmaExpression.hasSuffix("する"), lemmaReading.hasSuffix("する") {
            return String(lemmaReading.dropLast(2)) + "し"
        }
        if lemmaReading == "くる" || lemmaExpression == "来る" {
            return String(lemmaReading.dropLast(2)) + "こ"
        }
        if lemmaExpression.hasSuffix("る"),
           lemmaReading.hasSuffix("る"),
           isIchidanRuLemma(lemmaExpression: lemmaExpression, tags: tags) {
            return String(lemmaReading.dropLast())
        }
        return godanAStemReading(fromDictionaryReading: lemmaReading)
    }

    private static func godanAStemReading(fromDictionaryReading r: String) -> String? {
        guard let last = r.last else { return nil }
        let map: [Character: Character] = [
            "く": "か", "ぐ": "が", "す": "さ", "つ": "た", "ぬ": "な",
            "ぶ": "ば", "む": "ま", "る": "ら", "う": "わ",
        ]
        guard let a = map[last] else { return nil }
        return String(r.dropLast()) + String(a)
    }

    /// Godan volitional (行**こう**, 読**もう**) → inflected reading from dictionary form (行く/いく → いこう).
    private static func godanVolitionalReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String
    ) -> String? {
        let stem = String(surface.dropLast())
        guard let last = stem.last, godanVolitionalStemKana.contains(last) else { return nil }
        guard let dictFinal = godanVolitionalStemToDictFinal[last],
              lemmaExpression.hasSuffix(String(dictFinal)),
              lemmaReading.hasSuffix(String(dictFinal))
        else { return nil }
        return String(lemmaReading.dropLast()) + String(last) + "う"
    }

    private static let godanVolitionalStemKana: Set<Character> = ["お", "こ", "ご", "そ", "と", "の", "ぼ", "も", "ろ"]

    private static let godanVolitionalStemToDictFinal: [Character: Character] = [
        "お": "う", "こ": "く", "ご": "ぐ", "そ": "す", "と": "つ", "の": "ぬ", "ぼ": "ぶ", "も": "む", "ろ": "る",
    ]

    private static func stemReadingForMasuForms(lemmaExpression: String, lemmaReading: String, tags: String?) -> String? {
        if lemmaExpression.hasSuffix("する"), lemmaReading.hasSuffix("する") {
            return String(lemmaReading.dropLast(2)) + "し"
        }
        if lemmaExpression.hasSuffix("る") {
            if isIchidanRuLemma(lemmaExpression: lemmaExpression, tags: tags) {
                guard lemmaReading.hasSuffix("る") else { return nil }
                return String(lemmaReading.dropLast())
            }
            return godanRenyoReading(fromDictionaryReading: lemmaReading)
        }
        return godanRenyoReading(fromDictionaryReading: lemmaReading)
    }

    /// JMdict uses **v1** for ichidan (一段), **v5*** for godan (五段).
    private static func isIchidanVerbTag(_ tags: String?) -> Bool {
        guard let tags else { return false }
        return tags.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains("v1")
    }

    private static func isGodanVerbTag(_ tags: String?) -> Bool {
        guard let tags else { return false }
        return tags.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains { $0.hasPrefix("v5") }
    }

    private static let ichidanRuFallbackExpressions: Set<String> = [
        "見る", "寝る", "居る", "炒る", "煎る", "堪る", "為る", "射る",
    ]

    private static func isLikelyIchidanRuByOrthography(expression: String) -> Bool {
        if ichidanRuFallbackExpressions.contains(expression) { return true }
        guard expression.hasSuffix("る"), expression.count >= 2 else { return false }
        let chars = Array(expression)
        return isHiraganaCharacter(chars[chars.count - 2])
    }

    private static func isIchidanRuLemma(lemmaExpression: String, tags: String?) -> Bool {
        if isIchidanVerbTag(tags) { return true }
        if isGodanVerbTag(tags) { return false }
        return isLikelyIchidanRuByOrthography(expression: lemmaExpression)
    }

    private static func isHiraganaCharacter(_ c: Character) -> Bool {
        c.unicodeScalars.allSatisfy { (0x3040...0x309F).contains($0.value) }
    }

    /// Dictionary-form reading → 連用形 (い段) used before ます・て (godan).
    private static func godanRenyoReading(fromDictionaryReading r: String) -> String? {
        guard let last = r.last else { return nil }
        let map: [Character: Character] = [
            "く": "き", "ぐ": "ぎ", "す": "し", "つ": "ち", "ぬ": "に", "ぶ": "び", "む": "み", "る": "り", "う": "い",
        ]
        guard let i = map[last] else { return nil }
        return String(r.dropLast()) + String(i)
    }

    // MARK: - Compounds (other words sharing a kanji)

    /// Other dictionary entries whose `expression` contains one of `surface`'s kanji.
    /// Excludes `surface` itself; sorted by score so common words surface first. One row per sequence.
    func compounds(forSurface surface: String, limit: Int = 30) -> [JMDictEntry] {
        let trimmed = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let kanji = trimmed.filter { Self.isKanjiCharacter($0) }
        guard !kanji.isEmpty else { return [] }

        openDatabaseIfNeeded()
        guard let dbQueue else { return [] }

        // One LIKE clause per distinct kanji; an expression matches if it contains any of them.
        var seenKanji = Set<Character>()
        var clauses: [String] = []
        var args: [DatabaseValueConvertible] = []
        for k in kanji where seenKanji.insert(k).inserted {
            clauses.append("expression LIKE ? ESCAPE '\\'")
            args.append("%\(Self.escapeLike(String(k)))%")
        }
        guard !clauses.isEmpty else { return [] }
        args.append(trimmed)

        let sql = """
            SELECT * FROM entries
            WHERE (\(clauses.joined(separator: " OR ")))
                AND expression <> ?
                AND length(expression) > 1
            ORDER BY score DESC, id ASC
            """

        do {
            let rows = try dbQueue.read { db in
                try JMDictEntry.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            }
            // Collapse to one entry per sequence (highest score), preserving order.
            var seenSequence = Set<Int>()
            var out: [JMDictEntry] = []
            for row in rows where seenSequence.insert(row.sequence).inserted {
                out.append(row)
                if out.count >= limit { break }
            }
            return out
        } catch {
            shizenLog("JMDictStore: compounds query error: \(error)")
            return []
        }
    }

    /// Candidate two- or three-character, kanji-only expressions (e.g. 電球, 自動車),
    /// sorted by score. Cheap SQL-side filter only — callers still need to confirm every
    /// character is a real kanji (e.g. via `KanjidicStore`) since this excludes kana
    /// but not punctuation.
    func kanjiCompounds(characterCounts: [Int] = [2, 3], limit: Int = 400) -> [JMDictEntry] {
        openDatabaseIfNeeded()
        guard let dbQueue else { return [] }
        guard !characterCounts.isEmpty else { return [] }

        let placeholders = characterCounts.map { _ in "?" }.joined(separator: ", ")
        let sql = """
            SELECT * FROM entries
            WHERE length(expression) IN (\(placeholders))
                AND expression NOT GLOB '*[ぁ-んァ-ヶー]*'
            ORDER BY score DESC, id ASC
            LIMIT ?
            """

        do {
            return try dbQueue.read { db in
                var arguments: [DatabaseValueConvertible] = characterCounts.map { $0 }
                arguments.append(limit)
                return try JMDictEntry.fetchAll(db, sql: sql, arguments: StatementArguments(arguments))
            }
        } catch {
            shizenLog("JMDictStore: kanjiCompounds query error: \(error)")
            return []
        }
    }

    /// Candidate two-character, kanji-only expressions (e.g. 電球), sorted by score.
    /// Cheap SQL-side filter only — callers still need to confirm both characters are
    /// real kanji (e.g. via `KanjidicStore`) since this excludes kana but not punctuation.
    func twoCharacterKanjiCompounds(limit: Int = 400) -> [JMDictEntry] {
        kanjiCompounds(characterCounts: [2], limit: limit)
    }

    private static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - FTS search

    /// Full-text search over expression, reading, romaji, and glossary via the FTS5 index.
    /// Input is matched against all indexed columns; romaji input (e.g. "taberu") hits the
    /// pre-computed romaji column automatically.
    ///
    /// Each row is one sense, so ranking is per sense, and each word shows up once (its best sense):
    /// 1. Exact headword, reading, or romaji matches. Score is a sum of JMdict priority tags,
    ///    so a common compound such as 心がける would otherwise outrank the exact word こころ.
    /// 2. For English queries, how well the gloss matches (`GlossQueryMatcher`): a sense whose
    ///    gloss *is* "life" beats one that mentions it in passing, such as 受ける's
    ///    "to be given (e.g. life, talent)". Later senses rank a little lower.
    /// 3. Score, then FTS rank.
    func search(query rawQuery: String, limit: Int = 40) -> [JMDictEntry] {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        openDatabaseIfNeeded()
        guard let dbQueue else { return [] }

        let candidates: [SearchCandidate]
        do {
            candidates = try dbQueue.read { db in
                // Build an FTS5 query: "term*" for prefix matching on the last token.
                let ftsQuery = Self.buildFTSQuery(q)
                // Candidate pools: the most common words, and the closest text matches (bm25
                // favors short glosses, so it catches rare words whose gloss is exactly the
                // query). English prefixes match thousands of senses ("go*" → good, gold, …),
                // so English also gets a whole-word pool, or 行く never makes the cut for "go".
                var pools: [(match: String, order: String, size: Int)] = [
                    (ftsQuery, "e.score DESC, rank", 300),
                    (ftsQuery, "rank", 300),
                ]
                if GlossQueryMatcher(query: q) != nil {
                    pools.append((Self.buildFTSQuery(q, prefixLastToken: false), "e.score DESC, rank", 600))
                }
                var byID: [Int64: SearchCandidate] = [:]
                for pool in pools {
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT c.*,
                                (SELECT COUNT(*) FROM entries p
                                 WHERE p.id BETWEEN c.id - 60 AND c.id - 1
                                     AND p.sequence = c.sequence) AS sense_index
                            FROM (
                                SELECT e.*, f.romaji AS fts_romaji, rank AS fts_rank
                                FROM entries e
                                JOIN entries_fts f ON f.rowid = e.id
                                WHERE entries_fts MATCH ?
                                ORDER BY \(pool.order)
                                LIMIT ?
                            ) c
                            """,
                        arguments: [pool.match, pool.size]
                    )
                    for row in rows {
                        let entry = try JMDictEntry(row: row)
                        guard byID[entry.id] == nil else { continue }
                        byID[entry.id] = SearchCandidate(
                            entry: entry,
                            romaji: row["fts_romaji"],
                            ftsRank: row["fts_rank"] ?? 0,
                            senseIndex: row["sense_index"] ?? 0
                        )
                    }
                }
                return Array(byID.values)
            }
        } catch {
            // FTS query syntax error (e.g. user typed a bare operator) — fall back to prefix LIKE
            return searchFallback(query: q, limit: limit)
        }
        return Self.rankSearchCandidates(candidates, query: q, limit: limit)
    }

    private struct SearchCandidate {
        let entry: JMDictEntry
        let romaji: String?
        let ftsRank: Double
        /// 0 for a word's first sense, 1 for its second, and so on.
        let senseIndex: Int
    }

    private static func rankSearchCandidates(
        _ candidates: [SearchCandidate],
        query q: String,
        limit: Int
    ) -> [JMDictEntry] {
        let matcher = GlossQueryMatcher(query: q)
        struct Keyed {
            let candidate: SearchCandidate
            let exact: Int
            let bucket: Int
        }
        let keyed = candidates.map { c -> Keyed in
            let e = c.entry
            let isExactHeadword = e.expression == q || e.reading == q || e.primaryReading == q
            let isExactRomaji = c.romaji?.lowercased() == q.lowercased()
            var bucket = GlossQueryMatcher.noMatch
            if let matcher, let relevance = matcher.relevance(ofGlossary: e.glossary) {
                bucket = relevance + min(c.senseIndex, 2)
            }
            if isExactRomaji, matcher != nil {
                // "go" is romaji for 五 and 誤 as well as English for 行く. Rank the romaji hit
                // just below exact English glosses instead of pinning it, so ご words don't
                // bury 行く (and "taberu", with no English matches, still puts 食べる first).
                bucket = min(bucket, 1)
            }
            let pinned = isExactHeadword || (isExactRomaji && matcher == nil)
            return Keyed(candidate: c, exact: pinned ? 0 : 1, bucket: bucket)
        }
        let sorted = keyed.sorted { a, b in
            if a.exact != b.exact { return a.exact < b.exact }
            if a.bucket != b.bucket { return a.bucket < b.bucket }
            let sa = a.candidate.entry.score ?? 0, sb = b.candidate.entry.score ?? 0
            if sa != sb { return sa > sb }
            if a.candidate.senseIndex != b.candidate.senseIndex {
                return a.candidate.senseIndex < b.candidate.senseIndex
            }
            if a.candidate.ftsRank != b.candidate.ftsRank { return a.candidate.ftsRank < b.candidate.ftsRank }
            return a.candidate.entry.id < b.candidate.entry.id
        }
        // One row per word: the detail page opens by headword, so extra senses are noise.
        var seen = Set<String>()
        var results: [JMDictEntry] = []
        for k in sorted {
            let e = k.candidate.entry
            guard seen.insert("\(e.sequence)|\(e.expression)").inserted else { continue }
            results.append(e)
            if results.count >= limit { break }
        }
        return results
    }

    private func searchFallback(query: String, limit: Int) -> [JMDictEntry] {
        guard let dbQueue else { return [] }
        let pattern = query + "%"
        do {
            return try dbQueue.read { db in
                try JMDictEntry.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM entries
                        WHERE expression LIKE ? OR reading LIKE ?
                        ORDER BY
                            CASE
                                WHEN expression = ?
                                    OR reading = ?
                                    OR primary_reading = ?
                                THEN 0
                                ELSE 1
                            END,
                            score DESC,
                            id ASC
                        LIMIT ?
                        """,
                    arguments: [pattern, pattern, query, query, query, limit]
                )
            }
        } catch {
            return []
        }
    }

    private static func buildFTSQuery(_ input: String, prefixLastToken: Bool = true) -> String {
        // Split on whitespace, quote each token, append * for prefix match on the last token.
        var tokens = input.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return "\"\"" }
        let last = tokens.removeLast()
        let quoted = tokens.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
        let lastQ = "\"\(last.replacingOccurrences(of: "\"", with: "\"\""))\""
        return (quoted + [prefixLastToken ? lastQ + "*" : lastQ]).joined(separator: " ")
    }

    /// One lookup string per token: merge forward into the **longest** prefix whose concatenation is an exact lexical match.
    ///
    /// Greedy pair-merge fails when tokenizer emits お, 釣, り: お+釣 matches お釣 first and leaves り separate. Longest match yields お釣り for all three.
    ///
    /// Two-token `X+は` only merges if `Xは` is a listed compound; otherwise the lookup surface stays `X` and `は` (topic marker
    /// is not glued to the noun for JMdict, even when `Xは` is a headword like the greeting 今日は).
    func effectiveLookupSurfaces(for tokens: [JapaneseToken]) -> [String] {
        openDatabaseIfNeeded()
        guard let dbQueue, !tokens.isEmpty else {
            return tokens.map(\.text)
        }
        let maxPhraseTokens = 12
        do {
            return try dbQueue.read { db in
                var surfaces: [String] = []
                surfaces.reserveCapacity(tokens.count)
                var cache: [String: Bool] = [:]
                func hasExact(_ surface: String) throws -> Bool {
                    if let hit = cache[surface] { return hit }
                    let v = try Self.hasExactLexicalMatch(in: db, surface: surface)
                    cache[surface] = v
                    return v
                }

                var i = tokens.startIndex
                while i < tokens.endIndex {
                    let remaining = tokens.distance(from: i, to: tokens.endIndex)
                    let maxLen = min(maxPhraseTokens, remaining)
                    var runLength = 1
                    var surface = tokens[i].text
                    if maxLen >= 2 {
                        for len in (2...maxLen).reversed() {
                            let end = tokens.index(i, offsetBy: len)
                            let merged = tokens[i..<end].map(\.text).joined()
                            if len == 2, Self.mustKeepSplit(mergedSurface: merged) {
                                continue
                            }
                            if len == 2, tokens[i + 1].text == "は",
                               !Self.mergeCompoundWithTrailingHa.contains(merged) {
                                continue
                            }
                            if try hasExact(merged) {
                                runLength = len
                                surface = merged
                                break
                            }
                        }
                    }
                    for _ in 0..<runLength {
                        surfaces.append(surface)
                    }
                    i = tokens.index(i, offsetBy: runLength)
                }
                return surfaces
            }
        } catch {
            shizenLog("JMDictStore: query error: \(error)")
            return tokens.map(\.text)
        }
    }

    private static func hasExactLexicalMatch(in db: Database, surface: String) throws -> Bool {
        guard !surface.isEmpty else { return false }
        return try Int.fetchOne(
            db,
            sql: """
                SELECT 1 FROM entries
                WHERE expression = ? OR reading = ?
                    OR (primary_reading IS NOT NULL AND primary_reading = ?)
                LIMIT 1
                """,
            arguments: [surface, surface, surface]
        ) != nil
    }

    private func exactMatch(in db: Database, surface: String) throws -> [JMDictEntry]? {
        let rows = try JMDictEntry.fetchAll(
            db,
            sql: """
                SELECT * FROM entries
                WHERE expression = ? OR reading = ?
                    OR (primary_reading IS NOT NULL AND primary_reading = ?)
                ORDER BY score DESC, id ASC
                """,
            arguments: [surface, surface, surface]
        )
        return rows
    }

    private static func hasExactExpressionMatch(in db: Database, expression: String) throws -> Bool {
        guard !expression.isEmpty else { return false }
        return try Int.fetchOne(
            db,
            sql: """
                SELECT 1 FROM entries
                WHERE expression = ?
                LIMIT 1
                """,
            arguments: [expression]
        ) != nil
    }

    private static func expressionMatch(in db: Database, expression: String) throws -> [JMDictEntry] {
        try JMDictEntry.fetchAll(
            db,
            sql: """
                SELECT * FROM entries
                WHERE expression = ?
                ORDER BY score DESC, id ASC
                """,
            arguments: [expression]
        )
    }

    private func prefixMatchExpression(in db: Database, surface: String, limit: Int) throws -> [JMDictEntry] {
        // LIKE 'surface%'
        let pattern = surface + "%"
        return try JMDictEntry.fetchAll(
            db,
            sql: """
                SELECT * FROM entries
                WHERE expression LIKE ?
                ORDER BY score DESC, id ASC
                LIMIT ?
                """,
            arguments: [pattern, limit]
        )
    }

    /// `NLTokenizer` surfaces like 歩いて tail-trim to the lone kanji 歩, which is a separate JMdict headword (e.g. reading ほ)
    /// and often outranks the intended lemma 歩く. Skip that hit when the user’s surface clearly has okurigana.
    private static func shouldRejectSpuriousSingleKanjiTailMatch(trimmed: String, original: String) -> Bool {
        guard trimmed != original, isSingleUnifiedKanjiExpression(trimmed), containsHiragana(original) else {
            return false
        }
        return true
    }

    /// Tail-trim is for kana conjugations. Dropping a kanji (いい所 → いい) is a
    /// compound split, not a lemma — keep looking or miss so the original surface stays.
    private static func shouldRejectKanjiSuffixTailMatch(trimmed: String, original: String) -> Bool {
        guard trimmed != original, original.hasPrefix(trimmed) else { return false }
        return original.dropFirst(trimmed.count).contains(where: isKanjiCharacter)
    }

    /// Tail-trim is for kana conjugations, and conjugation is never katakana. Dropping
    /// katakana (ウォーターパーク → ウォーター) splits a loanword compound and shows the wrong
    /// word ("water"). Keep looking or miss, so the contextual gloss can cover the whole word.
    private static func shouldRejectKatakanaSuffixTailMatch(trimmed: String, original: String) -> Bool {
        guard trimmed != original, original.hasPrefix(trimmed) else { return false }
        let remainder = original.dropFirst(trimmed.count)
        guard !remainder.isEmpty else { return false }
        return remainder.unicodeScalars.allSatisfy { (0x30A1...0x30FF).contains($0.value) }
    }

    /// 立てられなくて tail-trims to the noun 立て. Leftover られ/ない/て is conjugation,
    /// not a shorter headword.
    private static func shouldRejectConjugationRemainderTailMatch(trimmed: String, original: String) -> Bool {
        guard trimmed != original, original.hasPrefix(trimmed) else { return false }
        let remainder = String(original.dropFirst(trimmed.count))
        guard !remainder.isEmpty else { return false }
        return conjugationRemainderPrefixes.contains { remainder == $0 || remainder.hasPrefix($0) }
    }

    private static let conjugationRemainderPrefixes: [String] = [
        "られなくちゃいけない",
        "られなきゃいけない",
        "られなければ",
        "られなかった",
        "られなくて",
        "られない",
        "られよう",
        "られて",
        "られた",
        "られる",
        "られ",
        "せられ",
        "させられ",
        "させて",
        "させた",
        "させる",
        "れなくちゃいけない",
        "れなきゃいけない",
        "れなければ",
        "れなかった",
        "れなくて",
        "れない",
        "れて",
        "れた",
        "れる",
        "なくちゃいけない",
        "なきゃいけない",
        "なければ",
        "なかった",
        "なくて",
        "ない",
    ]

    /// Honorific お / ご / 御 plus a kanji stem (お隣 → 隣, ご期待 → 期待). Kana-only
    /// remainders (おく, おいしい, ごめん) are not honorific prefixes. This is only a shape
    /// check: `lookup` tries it after the whole surface missed, so ご飯 and ご覧 keep
    /// their own entries.
    static func honorificPrefixSplit(_ surface: String) -> (prefix: String, stem: String)? {
        guard let first = surface.first, surface.count > 1,
              ["お", "ご", "御"].contains(first) else { return nil }
        let stem = String(surface.dropFirst())
        guard stem.contains(where: isKanjiCharacter) else { return nil }
        return (String(first), stem)
    }

    /// Prefix match is for incomplete input (食べ → 食べる). Do not jump to a
    /// longer lexical item (お隣 → お隣さん, 東京 → 東京大学).
    private static func shouldRejectLongerPrefixMatch(surface: String, matchExpression: String) -> Bool {
        guard matchExpression.hasPrefix(surface), matchExpression.count > surface.count else {
            return false
        }
        let extra = String(matchExpression.dropFirst(surface.count))
        if extra.contains(where: isKanjiCharacter) { return true }
        let nameSuffixes = ["さん", "さま", "ちゃん", "くん"]
        return nameSuffixes.contains { extra == $0 || extra.hasPrefix($0) }
    }

    /// MeCab may emit 初め when the page actually has 初めまして / 初めて / 初めに.
    /// Only grow by kana (plus a listed `Xは` compound) so 今日+は stays split.
    private func kanaExtendedExactMatch(
        wordSurface: String,
        rubySurface: String,
        range: Range<String.Index>?,
        in sentence: String
    ) -> String? {
        guard let range,
              !wordSurface.isEmpty,
              wordSurface.hasPrefix(rubySurface),
              String(sentence[range]) == rubySurface
        else { return nil }
        let start = range.lowerBound
        let maxLen = min(12, sentence.distance(from: start, to: sentence.endIndex))
        let minLen = wordSurface.count + 1
        guard maxLen >= minLen else { return nil }
        var best: String?
        for len in minLen...maxLen {
            let end = sentence.index(start, offsetBy: len)
            let candidate = String(sentence[start..<end])
            let extra = String(candidate.dropFirst(wordSurface.count))
            guard !extra.isEmpty, extra.allSatisfy(Self.isExtendedKana) else { break }
            if extra == "は", !Self.mergeCompoundWithTrailingHa.contains(candidate) {
                continue
            }
            if hasExactLexicalMatch(for: candidate) {
                best = candidate
            }
        }
        return best
    }

    private static func containsHiragana(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x3040...0x309F).contains($0.value) }
    }

    private static func isSingleUnifiedKanjiExpression(_ s: String) -> Bool {
        guard s.count == 1, let u = s.unicodeScalars.first else { return false }
        let v = u.value
        return (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v)
    }

    /// True when `buildInflectionLemmaCandidates` would try at least one dictionary-form rewrite (e.g. 歩いて → 歩く).
    private static func looksInflectedForLemmaGuess(_ surface: String) -> Bool {
        !buildInflectionLemmaCandidates(surface: surface).isEmpty
    }

    /// Map common inflected endings to dictionary-form guesses (best matching row wins on `score`).
    private func bestLemmaGuessExactMatch(
        in db: Database,
        surface: String,
        treatAsRenyoStem: Bool = false,
        surfaceKana: String,
        preferIkuOverOkonau: Bool = false,
        includeTaraTari: Bool = false
    ) throws -> [JMDictEntry]? {
        let guesses = Self.buildInflectionLemmaCandidates(
            surface: surface,
            treatAsRenyoStem: treatAsRenyoStem,
            includeTaraTari: includeTaraTari
        )
        let adjLemma = Self.iAdjectiveLemmaCandidate(surface: surface)
        let mustBeVerb = treatAsRenyoStem || Self.surfaceRequiresVerbLemma(surface)

        var bestAlignedRows: [JMDictEntry]?
        var bestAlignedScore = Int.min
        var bestRows: [JMDictEntry]?
        var bestScore = Int.min

        for g in guesses {
            if preferIkuOverOkonau, g == "行う" || g == "行なう" {
                continue
            }
            guard var rows = try exactMatch(in: db, surface: g), !rows.isEmpty else {
                shizenLog("JMDict bestLemma: candidate '\(g)' — no match")
                continue
            }
            let expressionRows = rows.filter { $0.expression == g }
            // Kana なる / する headwords are a suffix and slang; the verbs are 成る / 為る,
            // matched by reading. Keep those when only a verb will do (なって, しちゃった).
            if !expressionRows.isEmpty,
               !(mustBeVerb && !expressionRows.contains(where: Self.isVerbEntry)) {
                rows = expressionRows
            }
            // Same pins as exact kana lookups: なって is 成る, not 生る; いました is 居る, not 射る.
            if let pinned = Self.pinnedKanaHeadwords[g] {
                let pinnedRows = rows.filter { $0.expression == pinned }
                if !pinnedRows.isEmpty {
                    rows = pinnedRows
                }
            }
            if g == adjLemma {
                let adjRows = rows.filter { Self.isIAdjectiveEntry($0) }
                if !adjRows.isEmpty {
                    rows = adjRows
                } else if Self.iAdjectiveInflectionSuffix(in: surface) == "く" {
                    // 行く → 行い is a real noun; only accept く → い when tagged adj-i (赤く → 赤い).
                    continue
                } else {
                    let nonVerb = rows.filter { !Self.isVerbEntry($0) }
                    guard !nonVerb.isEmpty else { continue }
                    rows = nonVerb
                }
            } else if mustBeVerb {
                let verbRows = rows.filter { Self.isVerbEntry($0) }
                guard !verbRows.isEmpty else { continue }
                rows = verbRows
            }

            let aligned = rows.filter { entry in
                Self.inflectedReadingMatchesSurface(
                    surface: surface,
                    surfaceKana: surfaceKana,
                    entry: entry
                )
            }
            let top = rows.first?.score ?? Int.min
            if !aligned.isEmpty {
                let alignedTop = aligned.first?.score ?? Int.min
                if alignedTop > bestAlignedScore {
                    bestAlignedScore = alignedTop
                    bestAlignedRows = aligned
                }
            }
            if top > bestScore {
                bestScore = top
                bestRows = rows
            }
        }
        return bestAlignedRows ?? bestRows
    }

    private static func inflectedReadingMatchesSurface(
        surface: String,
        surfaceKana: String,
        entry: JMDictEntry
    ) -> Bool {
        let lemmaReading = entry.displayReading.trimmingCharacters(in: .whitespacesAndNewlines)
        let inflected = contextualReadingFromLemma(
            surface: surface,
            lemmaExpression: entry.expression,
            lemmaReading: lemmaReading,
            tags: entry.tags
        ) ?? lemmaReading
        if inflected == surface || inflected == surfaceKana { return true }
        guard !surfaceKana.isEmpty, inflected != lemmaReading else { return false }
        return surfaceKana == inflected
    }

    /// True when `entry` is a conjugation of `surface` (たべた → 食べる), not merely a shared reading.
    private func inflectionReadingLinesUp(
        surface: String,
        entry: JMDictEntry,
        inSentence sentence: String?
    ) -> Bool {
        let treatAsRenyoStem = Self.continuativeAuxiliaryFollows(surface, in: sentence)
        guard treatAsRenyoStem || Self.looksInflectedForLemmaGuess(surface) else { return false }
        // Furigana expansion reads JMdict. Call it outside any open `dbQueue` read.
        let surfaceKana = JapaneseTokenizer.hiraganaReading(for: surface)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.inflectedReadingMatchesSurface(
            surface: surface,
            surfaceKana: surfaceKana,
            entry: entry
        )
    }

    /// True when the surface ending unambiguously indicates a verb conjugation,
    /// so only verb lemma candidates should be considered.
    private static func surfaceRequiresVerbLemma(_ surface: String) -> Bool {
        // うるさくて / 高くない look like they end in て / ない but are i-adjective inflections.
        if iAdjectiveLemmaCandidate(surface: surface) != nil { return false }
        if teAuxiliarySplit(surface, allowBareCha: false) != nil { return true }
        let verbEndings = [
            "って", "んで", "いて", "いで", "して",
            "ました", "ます", "ません", "ましょう",
            "ています", "でいます", "ている", "でいる",
            "ていた", "でいた",
            "ており", "でおり", "ておる", "でおる",
            "てみたい", "でみたい", "てみる", "でみる",
            "てみた", "でみた", "てみて", "でみて",
            "られなかった", "られなくて", "られない", "られて", "られた", "られる",
            "れなかった", "れなくて", "れない",
            "なかった", "なくて", "なければ", "なきゃ", "なくちゃ",
            "ない", "て",
            "った", "んだ", "いた", "いだ", "した", "た",
            "たら", "だら", "たり", "だり",
            "よう", "ろう", "もう", "ぼう", "のう", "とう", "そう", "ごう", "こう", "おう",
        ]
        return verbEndings.contains { surface.hasSuffix($0) && surface.count > $0.count }
    }

    private static func isVerbEntry(_ entry: JMDictEntry) -> Bool {
        guard let tags = entry.tags else { return false }
        return tags.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains {
            $0.hasPrefix("v")
        }
    }

    private static func isIAdjectiveEntry(_ entry: JMDictEntry) -> Bool {
        guard let tags = entry.tags else { return false }
        return tags.split(whereSeparator: { $0 == " " || $0 == "\t" }).contains {
            $0.hasPrefix("adj-i")
        }
    }

    /// Longest-first i-adjective inflection endings (くて, かった, くない, adverbial く, …).
    private static let iAdjectiveInflectionSuffixes: [String] = [
        "くなかった",
        "くなくて",
        "くなければ",
        "くなくても",
        "くない",
        "かったら",
        "ければ",
        "けりゃ",
        "くても",
        "かった",
        "くて",
        "く",
    ]

    /// Dictionary-form guess for an i-adjective inflection (うるさくて → うるさい).
    /// Returns nil for verb-looking なくて/なかった that are not くなくて/くなかった.
    private static func iAdjectiveLemmaCandidate(surface: String) -> String? {
        guard let suffix = iAdjectiveInflectionSuffix(in: surface) else { return nil }
        let stem = String(surface.dropLast(suffix.count))
        guard !stem.isEmpty else { return nil }
        return stem + "い"
    }

    private static func iAdjectiveInflectionSuffix(in surface: String) -> String? {
        for suffix in iAdjectiveInflectionSuffixes {
            guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
            // 行かなくて / 行かなかった are verb negatives, not 赤い-style くて/かった.
            if suffix == "くて",
               surface.hasSuffix("なくて"),
               !surface.hasSuffix("くなくて") {
                continue
            }
            if suffix == "かった",
               surface.hasSuffix("なかった"),
               !surface.hasSuffix("くなかった") {
                continue
            }
            return suffix
        }
        return nil
    }

    /// 高い/たかい + 高くて → たかくて; うるさい + うるさくて → うるさくて.
    private static func iAdjectiveInflectedReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String
    ) -> String? {
        guard lemmaExpression.hasSuffix("い"),
              lemmaReading.hasSuffix("い"),
              lemmaReading.count > 1,
              let suffix = iAdjectiveInflectionSuffix(in: surface)
        else { return nil }
        let surfaceStem = String(surface.dropLast(suffix.count))
        let lemmaStem = String(lemmaExpression.dropLast())
        let readingStem = String(lemmaReading.dropLast())
        guard surfaceStem == lemmaStem || surfaceStem == readingStem else { return nil }
        return readingStem + suffix
    }

    private static func godanUFromIRenyoStem(_ stem: String) -> String? {
        guard let last = stem.last else { return nil }
        let map: [Character: Character] = [
            "き": "く", "ぎ": "ぐ", "し": "す", "ち": "つ", "に": "ぬ", "び": "ぶ", "み": "む", "り": "る", "い": "う",
        ]
        guard let u = map[last] else { return nil }
        return String(stem.dropLast()) + String(u)
    }

    /// Godan volitional stem (行**こ**, 読**も**) → dictionary う-form (行**く**, 読**む**).
    private static func godanUFromVolitionalStem(_ stem: String) -> String? {
        guard let last = stem.last, let dictFinal = godanVolitionalStemToDictFinal[last] else { return nil }
        return String(stem.dropLast()) + String(dictFinal)
    }

    /// Godan negative stem (行**か**, 飲**ま**) → dictionary う-form (行**く**, 飲**む**).
    private static func godanUFromNegativeStem(_ stem: String) -> String? {
        guard let last = stem.last else { return nil }
        let map: [Character: Character] = [
            "わ": "う", "あ": "う",
            "か": "く", "が": "ぐ", "さ": "す", "た": "つ", "な": "ぬ", "ば": "ぶ", "ま": "む", "ら": "る",
        ]
        guard let u = map[last] else { return nil }
        return String(stem.dropLast()) + String(u)
    }

    private static func addVerbLemmaCandidates(fromNegativeStem stem: String, add: (String) -> Void) {
        guard !stem.isEmpty else { return }
        if stem == "し" {
            add("する")
            return
        }
        if stem.last == "し" {
            add(String(stem.dropLast()) + "する")
        }
        add(stem + "る")
        if let g = godanUFromNegativeStem(stem) { add(g) }
        addUnwrappedVoiceLemmas(from: stem, add: add)
    }

    /// 立てられ → 立てる; 食べさせられ → 食べる; され → する.
    private static func addUnwrappedVoiceLemmas(from stem: String, add: (String) -> Void) {
        guard !stem.isEmpty else { return }
        if stem.hasSuffix("させられ"), stem.count > 4 {
            addDictionaryLemmas(fromVoiceInner: String(stem.dropLast(4)), add: add)
            return
        }
        if stem.hasSuffix("られ") {
            addDictionaryLemmas(fromVoiceInner: String(stem.dropLast(2)), add: add)
            return
        }
        if stem.hasSuffix("させ") {
            addDictionaryLemmas(fromVoiceInner: String(stem.dropLast(2)), add: add)
            return
        }
        if stem.hasSuffix("れ") {
            let inner = String(stem.dropLast())
            if let g = godanUFromNegativeStem(inner) { add(g) }
            addDictionaryLemmas(fromVoiceInner: inner, add: add)
        }
    }

    private static func addDictionaryLemmas(fromVoiceInner inner: String, add: (String) -> Void) {
        guard !inner.isEmpty else { return }
        if inner == "し" || inner == "さ" {
            add("する")
            return
        }
        if inner == "来" || inner == "こ" {
            add("来る")
            return
        }
        add(inner + "る")
        if let g = godanUFromNegativeStem(inner) { add(g) }
    }

    /// 遅れそうです: 遅れ is a noun in JMdict, but そう after it is the verb stem of 遅れる.
    private static func continuativeAuxiliaryFollows(_ surface: String, in sentence: String?) -> Bool {
        guard let sentence, !surface.isEmpty else { return false }
        var searchStart = sentence.startIndex
        while let range = sentence.range(of: surface, range: searchStart..<sentence.endIndex) {
            let after = sentence[range.upperBound...]
            if continuativeAuxiliarySuffixes.contains(where: { after.hasPrefix($0) }) {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    /// Longest-first 連用形 auxiliaries (そう / たい / すぎ…).
    private static let continuativeAuxiliarySuffixes: [String] = [
        "たかった",
        "たがって",
        "たがる",
        "そうです",
        "そうだ",
        "すぎました",
        "すぎます",
        "すぎる",
        "すぎた",
        "ながら",
        "そう",
        "すぎ",
        "たい",
        "たく",
    ]

    static func isRenyoStem(_ surface: String, of lemma: String) -> Bool {
        if lemma.hasSuffix("る"), String(lemma.dropLast()) == surface { return true }
        if let dict = godanUFromIRenyoStem(surface), dict == lemma { return true }
        return false
    }

    private static func addContinuativeAuxiliaryLemmaCandidates(from surface: String, add: (String) -> Void) {
        for suffix in continuativeAuxiliarySuffixes {
            guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
            let stem = String(surface.dropLast(suffix.count))
            // 行ってみたい is てみる + たい, not 行ってみ + たい (which invents 行ってみる).
            if (suffix == "たい" || suffix == "たく" || suffix == "たかった"),
               stem.hasSuffix("てみ") || stem.hasSuffix("でみ") {
                continue
            }
            addRenyoStemLemmaCandidates(from: stem, add: add)
            add(stem + "い")
        }
    }

    private static func addRenyoStemLemmaCandidates(from stem: String, add: (String) -> Void) {
        guard !stem.isEmpty else { return }
        add(stem + "る")
        if let g = godanUFromIRenyoStem(stem) { add(g) }
    }

    private static func continuativeAuxiliaryReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        for suffix in continuativeAuxiliarySuffixes {
            guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
            let stem = String(surface.dropLast(suffix.count))
            if (suffix == "たい" || suffix == "たく" || suffix == "たかった"),
               stem.hasSuffix("てみ") || stem.hasSuffix("でみ") {
                continue
            }
            guard let stemReading = renyoStemReading(
                surface: stem,
                lemmaExpression: lemmaExpression,
                lemmaReading: lemmaReading,
                tags: tags
            ) else { continue }
            return stemReading + suffix
        }
        return nil
    }

    private static func renyoStemReading(
        surface: String,
        lemmaExpression: String,
        lemmaReading: String,
        tags: String?
    ) -> String? {
        guard let stem = stemReadingForMasuForms(
            lemmaExpression: lemmaExpression,
            lemmaReading: lemmaReading,
            tags: tags
        ) else { return nil }
        if lemmaExpression.hasSuffix("る"),
           (surface + "る" == lemmaExpression || surface + "る" == lemmaReading) {
            return stem
        }
        if let dict = godanUFromIRenyoStem(surface),
           dict == lemmaExpression || dict == lemmaReading {
            return stem
        }
        return nil
    }

    /// `includeTaraTari` adds たら / たり and bare ちゃ / じゃ guesses. Pass it only after an exact match missed.
    private static func buildInflectionLemmaCandidates(
        surface: String,
        treatAsRenyoStem: Bool = false,
        includeTaraTari: Bool = false
    ) -> [String] {
        // 食べちゃった / やっちゃだめ / 食べてしまった: guess only from the te-form (recursing
        // also covers 騙されてしまい). The rules below would read しちゃった as a た-form of
        // しちゃく (試着). Bare ちゃ waits for the late pass so めっちゃ keeps its entry.
        if let split = teAuxiliarySplit(surface, allowBareCha: includeTaraTari) {
            // The te-form rules need a stem before して; bare しちゃう is する.
            if split.teForm == "して" {
                return ["する"]
            }
            return buildInflectionLemmaCandidates(surface: split.teForm)
        }

        var out: [String] = []
        var seen = Set<String>()
        func add(_ s: String) {
            guard !s.isEmpty, !seen.contains(s) else { return }
            seen.insert(s)
            out.append(s)
        }

        if let adj = iAdjectiveLemmaCandidate(surface: surface) {
            add(adj)
        }

        if treatAsRenyoStem {
            addRenyoStemLemmaCandidates(from: surface, add: add)
        }
        addContinuativeAuxiliaryLemmaCandidates(from: surface, add: add)

        if surface.hasSuffix("ましょう"), surface.count > 4 {
            addMasuStemLemmaCandidates(from: String(surface.dropLast(4)), add: add)
        }
        if surface.hasSuffix("ました"), surface.count > 3 {
            addMasuStemLemmaCandidates(from: String(surface.dropLast(3)), add: add)
        }
        if surface.hasSuffix("ません"), surface.count > 3 {
            addMasuStemLemmaCandidates(from: String(surface.dropLast(3)), add: add)
        }
        if surface.hasSuffix("ます"), surface.count > 2 {
            addMasuStemLemmaCandidates(from: String(surface.dropLast(2)), add: add)
        }
        addProgressiveLemmaCandidates(from: surface, add: add)
        addTeMiruLemmaCandidates(from: surface, add: add)
        addPassivePotentialLemmaCandidates(from: surface, add: add)
        if surface.hasSuffix("なくちゃいけない"), surface.count > 7 {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(7)), add: add)
        }
        if surface.hasSuffix("なきゃいけない"), surface.count > 6 {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(6)), add: add)
        }
        if surface.hasSuffix("なくちゃ"), surface.count > 4 {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(4)), add: add)
        }
        if surface.hasSuffix("なきゃ"), surface.count > 3 {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(3)), add: add)
        }
        if surface.hasSuffix("なければ"), surface.count > 4 {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(4)), add: add)
        }
        if surface.hasSuffix("なかった"), surface.count > 4 {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(4)), add: add)
        }
        if surface.hasSuffix("なくて"), surface.count > 3 {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(3)), add: add)
        }
        if surface.hasSuffix("ない"), surface.count > 2,
           !surface.hasSuffix("くない"),
           !surface.hasSuffix("くなかった"),
           !surface.hasSuffix("くなくて"),
           !surface.hasSuffix("ではない"),
           !surface.hasSuffix("じゃない")
        {
            addVerbLemmaCandidates(fromNegativeStem: String(surface.dropLast(2)), add: add)
        }
        addTeFormLemmaCandidates(from: surface, add: add)
        addTaFormLemmaCandidates(from: surface, add: add)

        // 伸ばしたら / 読んだら / 食べたり / 飲んだり: conditional たら and listing たり sit on
        // the た-form, so drop the last kana and guess from that (伸ばした → 伸ばす). Recursing
        // also covers 行かなかったら and 見ていたり; i-adjective かったら was handled above.
        // Only when the caller has already missed an exact match: やたら, あたり, 当たり, and
        // ばったり are words of their own, not やる / ある / 当たる / ばる.
        if includeTaraTari,
           ["たら", "だら", "たり", "だり"].contains(where: { surface.hasSuffix($0) && surface.count > $0.count }) {
            for lemma in buildInflectionLemmaCandidates(surface: String(surface.dropLast())) {
                add(lemma)
            }
        }

        // Tokenizer splits mid-contraction: 残ってる → 残っ + てる. The bare っ-final
        // stem is the godan 連用形 double-consonant form; try つ and う endings.
        if surface.hasSuffix("っ"), surface.count > 1 {
            let stem = String(surface.dropLast())
            add(stem + "つ")
            add(stem + "う")
            add(stem + "る")
        }

        // 探してる / 読んでた: casual ている / ていた.
        if (surface.hasSuffix("てる") || surface.hasSuffix("でる")
            || surface.hasSuffix("てた") || surface.hasSuffix("でた")),
           surface.count > 2 {
            addTeFormLemmaCandidates(from: String(surface.dropLast()), add: add)
        }

        if surface.hasSuffix("よう"), surface.count > 2 {
            add(String(surface.dropLast(2)) + "る")
        }
        if surface.hasSuffix("う"), surface.count > 2 {
            let stem = String(surface.dropLast())
            if let dict = godanUFromVolitionalStem(stem) { add(dict) }
        }

        return out
    }

    /// ます-stem lemmas, plus te-form lemmas when the stem is itself a te-form (探してます → 探す).
    private static func addMasuStemLemmaCandidates(from stem: String, add: (String) -> Void) {
        guard !stem.isEmpty else { return }
        add(stem + "る")
        if let g = godanUFromIRenyoStem(stem) { add(g) }
        if stem.hasSuffix("てい") || stem.hasSuffix("でい") {
            addTeFormLemmaCandidates(from: String(stem.dropLast()), add: add)
        }
        if stem.hasSuffix("て") || stem.hasSuffix("で") {
            addTeFormLemmaCandidates(from: stem, add: add)
        }
    }

    /// 探しています / 飲んでいる: strip いる / います and lemma-guess the te-form.
    private static func addProgressiveLemmaCandidates(from surface: String, add: (String) -> Void) {
        for auxiliary in progressiveAuxiliaries {
            for te in ["て", "で"] {
                let suffix = te + auxiliary
                guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
                addTeFormLemmaCandidates(from: String(surface.dropLast(auxiliary.count)), add: add)
            }
        }
    }

    /// 行ってみたい → 行く: strip みる / みたい and lemma-guess the te-form.
    private static func addTeMiruLemmaCandidates(from surface: String, add: (String) -> Void) {
        for auxiliary in teMiruAuxiliaries {
            guard surface.hasSuffix(auxiliary), surface.count > auxiliary.count else { continue }
            let afterTe = String(auxiliary.dropFirst())
            addTeFormLemmaCandidates(from: String(surface.dropLast(afterTe.count)), add: add)
        }
    }

    /// 立てられなくて → 立てる; 書かれなくて → 書く.
    private static func addPassivePotentialLemmaCandidates(from surface: String, add: (String) -> Void) {
        for suffix in ichidanVoiceSuffixes {
            guard surface.hasSuffix(suffix), surface.count > suffix.count else { continue }
            addUnwrappedVoiceLemmas(from: String(surface.dropLast(suffix.count)), add: add)
        }
        for suffix in godanVoiceSuffixes {
            guard surface.hasSuffix(suffix),
                  surface.count > suffix.count,
                  !surface.hasSuffix("ら" + suffix)
            else { continue }
            let aStem = String(surface.dropLast(suffix.count))
            if let g = godanUFromNegativeStem(aStem) { add(g) }
            addUnwrappedVoiceLemmas(from: aStem, add: add)
        }
    }

    private static func addTeFormLemmaCandidates(from surface: String, add: (String) -> Void) {
        if surface.hasSuffix("いて"), surface.count > 2 {
            add(String(surface.dropLast(2)) + "く")
        }
        if surface.hasSuffix("いで"), surface.count > 2 {
            add(String(surface.dropLast(2)) + "ぐ")
        }
        if surface.hasSuffix("って"), surface.count > 2 {
            let stem = String(surface.dropLast(2))
            // Try verb endings first so verb lemmas win score ties over nouns (e.g. やって→やる not やつ)
            add(stem + "る")
            add(stem + "う")
            add(stem + "つ")
            add(stem + "く") // 行く is irregular 行って
        }
        if surface.hasSuffix("んで"), surface.count > 2 {
            let stem = String(surface.dropLast(2))
            add(stem + "む")
            add(stem + "ぶ")
            add(stem + "ぬ")
        }
        if surface.hasSuffix("して"), surface.count > 2 {
            let stem = String(surface.dropLast(2))
            add(stem + "す")
            add(stem + "する")
        }
        if surface.hasSuffix("て"), surface.count > 1,
           !surface.hasSuffix("いて"),
           !surface.hasSuffix("って"),
           !surface.hasSuffix("んで"),
           !surface.hasSuffix("して"),
           !surface.hasSuffix("いで"),
           !surface.hasSuffix("くて"),
           !surface.hasSuffix("ぐて")
        {
            add(String(surface.dropLast()) + "る")
        }
    }

    private static func addTaFormLemmaCandidates(from surface: String, add: (String) -> Void) {
        if surface.hasSuffix("ました") { return }
        if surface.hasSuffix("いた"), surface.count > 2, !surface.hasSuffix("ました") {
            add(String(surface.dropLast(2)) + "く")
        }
        if surface.hasSuffix("いだ"), surface.count > 2 {
            add(String(surface.dropLast(2)) + "ぐ")
        }
        if surface.hasSuffix("った"), surface.count > 2 {
            let stem = String(surface.dropLast(2))
            add(stem + "る")
            add(stem + "う")
            add(stem + "つ")
            add(stem + "く")
        }
        if surface.hasSuffix("んだ"), surface.count > 2 {
            let stem = String(surface.dropLast(2))
            add(stem + "む")
            add(stem + "ぶ")
            add(stem + "ぬ")
        }
        if surface.hasSuffix("した"), surface.count > 2 {
            let stem = String(surface.dropLast(2))
            add(stem + "す")
            add(stem + "する")
        }
        if surface.hasSuffix("た"), surface.count > 1,
           !surface.hasSuffix("いた"),
           !surface.hasSuffix("った"),
           !surface.hasSuffix("んだ"),
           !surface.hasSuffix("した"),
           !surface.hasSuffix("ました")
        {
            add(String(surface.dropLast()) + "る")
        }
    }
}
