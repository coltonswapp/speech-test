//
//  JapaneseTokenizer.swift
//  shizen
//

#if canImport(Dictionary)
import Dictionary
#endif
import Foundation
import IPADic
import Mecab_Swift
import NaturalLanguage
import StringTools

// MARK: - Token Model

struct JapaneseToken: Identifiable {
    let id = UUID()
    let text: String
    let range: Range<String.Index>
    var isSelected: Bool = false
}

// MARK: - Backend preference

enum JapaneseTokenizerBackend: String, CaseIterable {
    case naturalLanguage
    case mecab
    case foundationModel
    case geminiFlash
    case geminiFlashLite
    case geminiFlash31Lite

    private static let defaultsKey = "JapaneseTokenizerBackend"

    /// Persisted app-wide tokenizer. Defaults to **MeCab** (IPADic).
    static var preferred: JapaneseTokenizerBackend {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let b = JapaneseTokenizerBackend(rawValue: raw) else { return .mecab }
            return b
        }
        set {
            guard preferred != newValue else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            NotificationCenter.default.post(name: .japaneseTokenizerBackendDidChange, object: nil)
        }
    }

    var displayName: String {
        switch self {
        case .naturalLanguage: return "NaturalLanguage"
        case .mecab: return "MeCab (IPADic)"
        case .foundationModel: return "Foundation model"
        case .geminiFlash: return "Gemini 2.5 Flash"
        case .geminiFlashLite: return "Gemini 2.5 Flash Lite"
        case .geminiFlash31Lite: return "Gemini 3.1 Flash Lite"
        }
    }

    var shortName: String {
        switch self {
        case .naturalLanguage: return "NL"
        case .mecab: return "MeCab"
        case .foundationModel: return "FM"
        case .geminiFlash: return "G-Flash"
        case .geminiFlashLite: return "G-Lite"
        case .geminiFlash31Lite: return "G-3.1-Lite"
        }
    }

    var geminiModel: GeminiJapaneseTokenizer.Model? {
        switch self {
        case .geminiFlash: return .flash
        case .geminiFlashLite: return .flashLite
        case .geminiFlash31Lite: return .flash31Lite
        default: return nil
        }
    }
}

extension Notification.Name {
    static let japaneseTokenizerBackendDidChange = Notification.Name("JapaneseTokenizerBackendDidChange")
}

// MARK: - LLM segmentation validation

enum JapaneseSegmentationMapping {

    /// Maps model surfaces to tokens only when every surface is an exact input substring in order.
    static func validatedTokens(from surfaces: [String], in text: String) -> [JapaneseToken]? {
        guard !surfaces.isEmpty else {
            shizenLog("[JapaneseSegmentationMapping] rejected: no surfaces returned")
            return nil
        }

        var tokens: [JapaneseToken] = []
        tokens.reserveCapacity(surfaces.count)
        var searchStart = text.startIndex

        for surface in surfaces {
            let word = surface.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isAcceptableSurface(word) else {
                shizenLog("[JapaneseSegmentationMapping] rejected: blank surface in \(surfaces)")
                return nil
            }
            guard let range = text.range(of: word, range: searchStart..<text.endIndex) else {
                shizenLog("[JapaneseSegmentationMapping] rejected: surface \"\(word)\" not found in order in \"\(text)\" (searched from remaining: \"\(text[searchStart...])\")")
                return nil
            }

            if !isAllPunctuationOrWhitespace(word) {
                tokens.append(JapaneseToken(text: word, range: range))
            }
            searchStart = range.upperBound
        }

        tokens = splitOnInternalPunctuation(tokens, in: text)

        guard coversInput(tokens, in: text) else {
            let significantInput = text.filter { !$0.isWhitespace && !isAllPunctuationOrWhitespace(String($0)) }
            let mapped = tokens.map(\.text).joined().filter { !$0.isWhitespace }
            shizenLog("[JapaneseSegmentationMapping] rejected: coverage \(mapped.count)/\(significantInput.count) chars below 90% threshold for \"\(text)\"")
            return nil
        }
        return tokens
    }

    /// Non-empty surfaces only. Latin letters/digits are allowed when they appear
    /// verbatim in the input — `range(of:)` below rejects invented romaji.
    private static func isAcceptableSurface(_ word: String) -> Bool {
        !word.isEmpty
    }

    /// Punctuation that always ends a dictionary-lookup token.
    /// Ideographic comma/stop (`、` `。`) are listed explicitly: they are not
    /// reliably in `CharacterSet.punctuationCharacters`, so MeCab, NLTokenizer,
    /// and LLM backends can otherwise emit a single token like `え、いいん`.
    private static let tokenBoundaryPunctuation = CharacterSet(
        charactersIn: "。．.｡､、，,！!？?…⋯‥・･：:；;「」『』【】（）()［］[]〜~"
    ).union(.punctuationCharacters)

    static func isAllPunctuationOrWhitespace(_ word: String) -> Bool {
        !word.isEmpty && word.unicodeScalars.allSatisfy { scalar in
            tokenBoundaryPunctuation.contains(scalar)
                || CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
    }

    /// Splits any token that contains comma/period/quote-like punctuation into
    /// the surrounding lookup units and drops the punctuation itself.
    static func splitOnInternalPunctuation(_ tokens: [JapaneseToken], in fullText: String) -> [JapaneseToken] {
        var out: [JapaneseToken] = []
        out.reserveCapacity(tokens.count)
        for token in tokens {
            out.append(contentsOf: splitTokenOnPunctuation(token, in: fullText))
        }
        return out
    }

    private static func splitTokenOnPunctuation(_ token: JapaneseToken, in fullText: String) -> [JapaneseToken] {
        let surface = token.text
        guard surface.unicodeScalars.contains(where: { tokenBoundaryPunctuation.contains($0) }) else {
            return [token]
        }

        var pieces: [JapaneseToken] = []
        var pieceStart: String.Index?
        var index = token.range.lowerBound
        while index < token.range.upperBound {
            let next = fullText.index(after: index)
            let char = String(fullText[index..<next])
            if isAllPunctuationOrWhitespace(char) {
                if let start = pieceStart {
                    let range = start..<index
                    let text = String(fullText[range])
                    if !text.isEmpty {
                        pieces.append(JapaneseToken(text: text, range: range))
                    }
                    pieceStart = nil
                }
            } else if pieceStart == nil {
                pieceStart = index
            }
            index = next
        }
        if let start = pieceStart {
            let range = start..<token.range.upperBound
            let text = String(fullText[range])
            if !text.isEmpty {
                pieces.append(JapaneseToken(text: text, range: range))
            }
        }
        return pieces
    }

    private static func coversInput(_ tokens: [JapaneseToken], in text: String) -> Bool {
        let significantInput = text.filter { !$0.isWhitespace && !isAllPunctuationOrWhitespace(String($0)) }
        guard !significantInput.isEmpty else { return true }

        let mapped = tokens.map(\.text).joined().filter { !$0.isWhitespace }
        guard !mapped.isEmpty else { return false }
        return mapped.count >= Int(Double(significantInput.count) * 0.9)
    }

    /// Glues the colloquial explanatory ending ん+です/だ (and a following softener like けど/か/よ/から/が)
    /// into a single tappable token, since a learner looking up "ん" or "です" alone gets a useless hit.
    /// Backstops the Gemini prompt instructions for cases where the model doesn't comply.
    static func mergeColloquialExplanatorySuffixes(_ tokens: [JapaneseToken], in fullText: String) -> [JapaneseToken] {
        guard tokens.count >= 2 else { return tokens }
        var t = tokens
        var changed = true
        while changed {
            changed = false
            var out: [JapaneseToken] = []
            out.reserveCapacity(t.count)
            var i = 0
            while i < t.count {
                if i + 1 < t.count,
                   let merged = mergeExplanatorySuffixPairIfNeeded(t[i], t[i + 1], in: fullText) {
                    out.append(merged)
                    i += 2
                    changed = true
                } else {
                    out.append(t[i])
                    i += 1
                }
            }
            t = out
        }
        return t
    }

    private static let explanatoryCopulas: Set<String> = ["です", "だ"]
    private static let explanatorySofteners: Set<String> = ["けど", "か", "よ", "から", "が"]

    private static func mergeExplanatorySuffixPairIfNeeded(
        _ a: JapaneseToken,
        _ b: JapaneseToken,
        in fullText: String
    ) -> JapaneseToken? {
        guard a.range.upperBound == b.range.lowerBound else { return nil }

        let isNGlue = a.text == "ん" && explanatoryCopulas.contains(b.text)
        let isSoftenerGlue = (a.text.hasPrefix("ん") && (a.text.hasSuffix("です") || a.text.hasSuffix("だ")))
            && explanatorySofteners.contains(b.text)
        guard isNGlue || isSoftenerGlue else { return nil }

        let mergedRange = a.range.lowerBound..<b.range.upperBound
        let merged = String(fullText[mergedRange])
        guard !merged.isEmpty else { return nil }
        return JapaneseToken(text: merged, range: mergedRange)
    }
}

// MARK: - Tokenizer

final class JapaneseTokenizer {

    private let backend: JapaneseTokenizerBackend
    private let nlTokenizer: NLTokenizer

    /// Greetings and fixed phrases: final は is not the topic marker and must not be split from the rest.
    private static let doNotSplitTrailingHa: Set<String> = [
        "こんにちは", "こんばんは", "おはよう", "おはようございます", "ありがとう", "ありがとうございます",
    ]

    init(backend: JapaneseTokenizerBackend = .preferred) {
        self.backend = backend
        nlTokenizer = NLTokenizer(unit: .word)
        nlTokenizer.setLanguage(.japanese)
    }

    func tokenize(_ text: String) -> [JapaneseToken] {
        switch backend {
        case .mecab:
            return Self.tokenizeWithMecab(text, nlFallback: nlTokenizer)
        case .naturalLanguage:
            return Self.tokenizeWithNaturalLanguage(text, tokenizer: nlTokenizer)
        case .foundationModel, .geminiFlash, .geminiFlashLite, .geminiFlash31Lite:
            return Self.tokenizeWithMecab(text, nlFallback: nlTokenizer)
        }
    }

    // MARK: - Side-by-side comparison (always runs both engines)

    /// Surfaces only — useful for debugging and A/B display.
    static func comparisonTokenSurfaces(for text: String) -> (nl: [String], mecab: [String]) {
        let nlTok = NLTokenizer(unit: .word)
        nlTok.setLanguage(.japanese)
        let nl = Self.tokenizeWithNaturalLanguage(text, tokenizer: nlTok).map(\.text)
        let mc = Self.tokenizeWithMecab(text, nlFallback: nlTok).map(\.text)
        return (nl, mc)
    }

    // MARK: - MeCab (shared, locked — libmecab is not thread-safe)

    private static let mecabLock = NSLock()
    private static var mecabEngine: Tokenizer?
    private static var mecabInitFailed = false

    private static func tokenizeWithMecab(_ text: String, nlFallback nlTokenizer: NLTokenizer) -> [JapaneseToken] {
        if mecabInitFailed {
            return tokenizeWithNaturalLanguage(text, tokenizer: nlTokenizer)
        }
        mecabLock.lock()
        defer { mecabLock.unlock() }
        if mecabEngine == nil {
            do {
                mecabEngine = try Tokenizer(dictionary: IPADic())
            } catch {
                mecabInitFailed = true
                return tokenizeWithNaturalLanguage(text, tokenizer: nlTokenizer)
            }
        }
        guard let engine = mecabEngine else {
            return tokenizeWithNaturalLanguage(text, tokenizer: nlTokenizer)
        }

        let annotations = engine.tokenize(text: text, transliteration: .hiragana)
        var tokens: [JapaneseToken] = []
        tokens.reserveCapacity(annotations.count)
        for ann in annotations {
            let word = ann.base
            if !word.isEmpty, !JapaneseSegmentationMapping.isAllPunctuationOrWhitespace(word) {
                tokens.append(JapaneseToken(text: word, range: ann.range))
            }
        }
        return postProcessTokens(tokens, in: text)
    }

    /// Shared cleanup for both NL and MeCab token streams (punctuation splits, inflection glue).
    private static func postProcessTokens(_ tokens: [JapaneseToken], in text: String) -> [JapaneseToken] {
        var t = JapaneseSegmentationMapping.splitOnInternalPunctuation(tokens, in: text)
        t = splitFinalHaParticle(from: t, in: text)
        t = splitAdjectiveNounForLookup(from: t, in: text)
        t = mergeSplitInflectionTokens(from: t, in: text)
        return t
    }

    // MARK: - Natural Language + heuristics (original pipeline)

    private static func tokenizeWithNaturalLanguage(_ text: String, tokenizer: NLTokenizer) -> [JapaneseToken] {
        tokenizer.string = text
        var tokens: [JapaneseToken] = []

        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range])
            if !word.isEmpty, !JapaneseSegmentationMapping.isAllPunctuationOrWhitespace(word) {
                tokens.append(JapaneseToken(text: word, range: range))
            }
            return true
        }
        return postProcessTokens(tokens, in: text)
    }

    /// `NLTokenizer` often splits te-forms, negatives, and polite endings (歩い+て, 行き+ましょう). Rejoin those
    /// into one tappable unit when spans are contiguous; also merge any run that forms an exact JMdict headword
    /// (e.g. お+釣+り), except pairs marked `JMDictStore.mustKeepSplit`.
    private static func mergeSplitInflectionTokens(from tokens: [JapaneseToken], in fullText: String) -> [JapaneseToken] {
        guard tokens.count >= 2 else { return tokens }
        var t = tokens
        var changed = true
        while changed {
            changed = false
            var out: [JapaneseToken] = []
            out.reserveCapacity(t.count)
            var i = 0
            while i < t.count {
                if i + 1 < t.count,
                   let merged = mergePairIfNeeded(t[i], t[i + 1], in: fullText) {
                    out.append(merged)
                    i += 2
                    changed = true
                } else {
                    out.append(t[i])
                    i += 1
                }
            }
            t = out
        }
        return t
    }

    private static func mergePairIfNeeded(_ a: JapaneseToken, _ b: JapaneseToken, in fullText: String) -> JapaneseToken? {
        guard a.range.upperBound == b.range.lowerBound else { return nil }
        let mergedRange = a.range.lowerBound..<b.range.upperBound
        let merged = String(fullText[mergedRange])
        guard !merged.isEmpty else { return nil }
        if JMDictStore.mustKeepSplit(mergedSurface: merged) { return nil }
        if b.text == "は" { return nil }
        let dictHit = JMDictStore.shared.hasExactLexicalMatch(for: merged)
        let glue = shouldGlueInflectionSuffix(firstText: a.text, secondText: b.text)
        guard glue || dictHit else { return nil }
        return JapaneseToken(text: merged, range: mergedRange)
    }

    private static func shouldGlueInflectionSuffix(firstText: String, secondText: String) -> Bool {
        switch secondText {
        case "て", "ちゃ", "ちゃう", "ちゃい", "ちゃった", "ちゃって":
            return true
        case "た":
            return true
        case "ない", "なかった", "なくて", "なければ", "なくちゃ", "なきゃ", "なくちゃいけない", "なきゃいけない":
            return true
        case "ましょう", "ます", "ました", "ません", "ませんでした":
            return true
        case "たい", "たく", "たかった":
            return true
        case "みたい":
            return firstText.hasSuffix("て") || firstText.hasSuffix("で")
        case "られ", "られない", "られなくて", "られて", "られた", "られる":
            return true
        case "で":
            guard let last = firstText.last else { return false }
            return last == "ん" || last == "い" || last == "っ"
        default:
            return false
        }
    }

    private static let splitTwoPartLookupPhrases: [(whole: String, first: String, second: String)] = [
        ("いい天気", "いい", "天気"),
        ("良い天気", "良い", "天気"),
    ]

    private static func splitAdjectiveNounForLookup(
        from tokens: [JapaneseToken],
        in fullText: String
    ) -> [JapaneseToken] {
        var out: [JapaneseToken] = []
        out.reserveCapacity(tokens.count + 1)
        for t in tokens {
            if let spec = splitTwoPartLookupPhrases.first(where: { t.text == $0.whole }) {
                let r = t.range
                guard String(fullText[r]) == t.text,
                      let mid = fullText.index(
                          r.lowerBound,
                          offsetBy: spec.first.count,
                          limitedBy: r.upperBound
                      ),
                      mid < r.upperBound
                else {
                    out.append(t)
                    continue
                }
                out.append(JapaneseToken(text: spec.first, range: r.lowerBound..<mid))
                out.append(JapaneseToken(text: spec.second, range: mid..<r.upperBound))
            } else {
                out.append(t)
            }
        }
        return out
    }

    private static func splitFinalHaParticle(from tokens: [JapaneseToken], in fullText: String) -> [JapaneseToken] {
        var out: [JapaneseToken] = []
        out.reserveCapacity(tokens.count + 2)
        for t in tokens {
            let s = t.text
            if s == "は" || s.count < 2 {
                out.append(t)
                continue
            }
            if Self.doNotSplitTrailingHa.contains(s) {
                out.append(t)
                continue
            }
            if !s.hasSuffix("は") {
                out.append(t)
                continue
            }
            let base = String(s.dropLast())
            if base.isEmpty {
                out.append(t)
                continue
            }
            let r = t.range
            let haStart = fullText.index(before: r.upperBound)
            guard fullText[haStart..<r.upperBound] == "は" else {
                out.append(t)
                continue
            }
            let prefixR = r.lowerBound..<haStart
            out.append(JapaneseToken(text: base, range: prefixR))
            out.append(JapaneseToken(text: "は", range: haStart..<r.upperBound))
        }
        return out
    }
}

// MARK: - Furigana (shared MeCab engine)

extension JapaneseTokenizer {
    /// MeCab tokenization + JMDict reading lookups are expensive and depend only on `text` —
    /// never on font. Callers that rebuild furigana purely for a font/weight change (e.g. the
    /// emphasis animation in DialogueExperimentViewController, which reruns this on nearly every
    /// display-link tick) would otherwise redo this work every frame, which is what was causing
    /// the animation to drop frames. Cache by text so a font-only change is a cache hit.
    ///
    /// Ranges are cached as UTF-16 `NSRange`s, not `Range<String.Index>`: a `String.Index` is
    /// only valid for the exact string instance it was created from, and a cache hit hands the
    /// result to a different (equal-content) instance whose backing storage may differ.
    private final class FuriganaAnnotationsBox {
        let entries: [(reading: String, nsRange: NSRange)]
        init(_ entries: [(reading: String, nsRange: NSRange)]) { self.entries = entries }

        func annotations(in text: String) -> [FuriganaAnnotation] {
            entries.compactMap { entry in
                guard let range = Range(entry.nsRange, in: text) else { return nil }
                return FuriganaAnnotation(reading: entry.reading, range: range)
            }
        }
    }

    private static let furiganaAnnotationsCache = NSCache<NSString, FuriganaAnnotationsBox>()

    /// Expands kanji via furigana so mixed surfaces become kana (探してます → さがしてます).
    /// When `inSentence` contains `text`, readings are taken from the sentence so a
    /// headword shown in isolation (Breakdown header) matches the line ruby.
    static func hiraganaReading(for text: String, inSentence sentence: String? = nil) -> String {
        let annotations = furiganaAnnotations(for: text, inSentence: sentence)
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard !annotations.isEmpty else { return text }

        var result = ""
        var cursor = text.startIndex
        for annotation in annotations {
            guard annotation.range.lowerBound >= cursor,
                  annotation.range.upperBound <= text.endIndex
            else { continue }
            result += text[cursor..<annotation.range.lowerBound]
            result += annotation.reading
            cursor = annotation.range.upperBound
        }
        result += text[cursor...]
        return result
    }

    /// Readings whose ruby range overlaps `substring` in `text`, in order.
    static func rubyReadings(covering substring: String, in text: String) -> [String] {
        guard let range = text.range(of: substring) else { return [] }
        return furiganaAnnotations(for: text)
            .filter { $0.range.lowerBound < range.upperBound && $0.range.upperBound > range.lowerBound }
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
            .map(\.reading)
    }

    /// Sentence ruby, or the slice of that ruby that sits on `text` when `text` appears in `sentence`.
    static func furiganaAnnotations(for text: String, inSentence sentence: String?) -> [FuriganaAnnotation] {
        let trimmedSentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedSentence.isEmpty, trimmedSentence != text,
              let hostRange = trimmedSentence.range(of: text) else {
            return furiganaAnnotations(for: text)
        }
        return furiganaAnnotations(for: trimmedSentence).compactMap { annotation in
            let start = annotation.range.lowerBound < hostRange.lowerBound
                ? hostRange.lowerBound : annotation.range.lowerBound
            let end = annotation.range.upperBound > hostRange.upperBound
                ? hostRange.upperBound : annotation.range.upperBound
            guard start < end else { return nil }
            let startOffset = trimmedSentence.distance(from: hostRange.lowerBound, to: start)
            let endOffset = trimmedSentence.distance(from: hostRange.lowerBound, to: end)
            let mappedStart = text.index(text.startIndex, offsetBy: startOffset)
            let mappedEnd = text.index(text.startIndex, offsetBy: endOffset)
            return FuriganaAnnotation(reading: annotation.reading, range: mappedStart..<mappedEnd)
        }
    }

    /// Clip readings are full pronunciations, including okurigana. Keep them local to
    /// this occurrence — another clip can pronounce the exact same text differently.
    static func clipFurigana(
        for text: String,
        readings: [(range: NSRange?, reading: String?)]
    ) -> (annotations: [FuriganaAnnotation], kana: [Range<String.Index>: String]) {
        var annotations = furiganaAnnotations(for: text)
        var kana: [Range<String.Index>: String] = [:]
        for item in readings {
            guard let span = item.range, let range = Range(span, in: text),
                  let raw = item.reading,
                  text[range].unicodeScalars.contains(where: { $0.properties.isIdeographic }),
                  let reading = normalizedClipReading(raw),
                  let ruby = alignedRuby(for: text, range: range, reading: reading)
            else { continue }
            // A token boundary can cut across a single compound or counter reading.
            // Never remove the ruby on the other side of that boundary.
            let overlaps = annotations.filter { $0.range.overlaps(range) }
            guard overlaps.allSatisfy({ range.lowerBound <= $0.range.lowerBound &&
                                        $0.range.upperBound <= range.upperBound }) else { continue }
            kana[range] = reading
            // Preserve finer local splits when the pronunciations already agree.
            if overlaps.map(\.reading).joined() == ruby.map(\.reading).joined() { continue }
            annotations.removeAll { $0.range.overlaps(range) }
            annotations.append(contentsOf: ruby)
        }
        return (annotations.sorted { $0.range.lowerBound < $1.range.lowerBound }, kana)
    }

    private static func normalizedClipReading(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let kana = trimmed.applyingTransform(.hiraganaToKatakana, reverse: true),
              kana.unicodeScalars.allSatisfy({ (0x3041...0x3096).contains($0.value) || $0 == "ー" })
        else { return nil }
        return kana
    }

    static func alignedRuby(
        for text: String, range: Range<String.Index>, reading: String
    ) -> [FuriganaAnnotation]? {
        let runs = rubySurfaceRuns(in: range, text: text)
        guard !runs.isEmpty else { return nil }
        return alignReadingToKanjiRuns(runs: runs, reading: reading)
    }

    static func furiganaAnnotations(for text: String) -> [FuriganaAnnotation] {
        guard !text.isEmpty else { return [] }
        if mecabInitFailed { return [] }

        let cacheKey = text as NSString
        if let cached = furiganaAnnotationsCache.object(forKey: cacheKey) {
            return cached.annotations(in: text)
        }

        mecabLock.lock()
        defer { mecabLock.unlock() }

        if let cached = furiganaAnnotationsCache.object(forKey: cacheKey) {
            return cached.annotations(in: text)
        }

        if mecabEngine == nil {
            do {
                mecabEngine = try Tokenizer(dictionary: IPADic())
            } catch {
                mecabInitFailed = true
                return []
            }
        }
        guard let engine = mecabEngine else { return [] }

        let tokenAnnotations = engine.tokenize(text: text, transliteration: .hiragana)
        let annotations = engine.furiganaAnnotations(for: text, transliteration: .hiragana, options: [.kanjiOnly])
        let compounds = kanjiCompounds(in: tokenAnnotations, text: text)

        var result: [FuriganaAnnotation] = []
        result.reserveCapacity(annotations.count)
        var consumedCompounds = Set<Int>()
        var consumedParentStarts = Set<Int>()
        for annotation in annotations {
            // MeCab split a dictionary compound across tokens (一+人): collapse the contained
            // annotations into one ruby spanning the whole compound, since jukujikun readings
            // (ひとり) cannot be split per kanji.
            if let ci = compounds.firstIndex(where: { compound in
                compound.range.lowerBound <= annotation.range.lowerBound
                    && compound.range.upperBound >= annotation.range.upperBound
            }) {
                if consumedCompounds.insert(ci).inserted {
                    result.append(contentsOf: splitMixedKanjiKanaRuby(
                        FuriganaAnnotation(reading: compounds[ci].reading, range: compounds[ci].range),
                        in: text
                    ))
                }
                continue
            }

            let rubySurface = String(text[annotation.range])
            let parent = tokenAnnotations.first { ann in
                ann.range.lowerBound <= annotation.range.lowerBound
                    && ann.range.upperBound >= annotation.range.upperBound
            }
            let wordSurface = parent.map(\.base) ?? rubySurface
            let wordReading = parent?.reading ?? annotation.reading
            let wordDictionaryForm = parent?.dictionaryForm
            // Isolated 何色 is one MeCab token with per-kanji ruby (なに+しょく). Collapse
            // to the dictionary reading for the whole headword, then split only if confident.
            if let parent,
               isKanjiOnlySurface(wordSurface),
               wordSurface.count >= 2,
               !(startsWithNumeral(wordSurface) && !numeralJukujikunCompounds.contains(wordSurface)
                    && wordSurface.first != "何"),
               let mergedReading = JMDictStore.shared.compoundMergedReading(
                    forSurface: wordSurface,
                    mecabReading: wordReading,
                    in: text,
                    at: parent.range
               ) {
                let parentStart = parent.range.lowerBound.utf16Offset(in: text)
                if consumedParentStarts.insert(parentStart).inserted {
                    let kanjiEnd = kanjiBlockEnd(in: parent, text: text)
                    let range = parent.range.lowerBound..<kanjiEnd
                    result.append(contentsOf: splitMixedKanjiKanaRuby(
                        FuriganaAnnotation(reading: mergedReading, range: range),
                        in: text
                    ))
                }
                continue
            }
            // 〜方 after a verb stem is "way of doing" (上げ方, 読み方): always かた, never ほう.
            if rubySurface == "方",
               let previous = tokenAnnotations.last(where: { $0.range.upperBound <= annotation.range.lowerBound }),
               previous.range.upperBound == annotation.range.lowerBound,
               previous.partOfSpeech == .verb {
                result.append(FuriganaAnnotation(reading: "かた", range: annotation.range))
                continue
            }
            let reading = JMDictStore.shared.preferredKanjiRubyReading(
                wordSurface: wordSurface,
                wordReading: wordReading,
                rubySurface: rubySurface,
                rubyReading: annotation.reading,
                in: text,
                at: annotation.range,
                wordDictionaryForm: wordDictionaryForm
            )
            let resolved = reading != annotation.reading
                ? FuriganaAnnotation(reading: reading, range: annotation.range)
                : annotation
            result.append(contentsOf: splitMixedKanjiKanaRuby(resolved, in: text))
        }
        result = applyNumeralCounterSoundChanges(result, in: text)
        result = overlayCounterReadings(result, tokens: tokenAnnotations, text: text)
        furiganaAnnotationsCache.setObject(
            FuriganaAnnotationsBox(result.map { (reading: $0.reading, nsRange: NSRange($0.range, in: text)) }),
            forKey: cacheKey
        )
        return result
    }

    // MARK: - Compound merge (dictionary-driven)

    /// A run of adjacent kanji-only MeCab tokens whose concatenation is a JMdict headword
    /// (一+人 → 一人, 案内+板 → 案内板), rendered as a single ruby annotation.
    private struct KanjiCompound {
        let range: Range<String.Index>
        let reading: String
    }

    private static let compoundMergeMaxRunLength = 4

    /// Numeral+counter readings are compositional (三人 → さんにん) and context-sensitive
    /// (十分 = じゅっぷん vs じゅうぶん), so MeCab reads them better than a score-ranked dictionary
    /// lookup; numeral-led runs merge only for the closed jukujikun class.
    private static let numeralJukujikunCompounds: Set<String> = ["一人", "二人", "二十歳"]

    private static func kanjiCompounds(in tokens: [Annotation], text: String) -> [KanjiCompound] {
        var out: [KanjiCompound] = []
        var i = 0
        while i < tokens.count {
            guard !leadingKanjiBlock(in: tokens[i].base).isEmpty else {
                i += 1
                continue
            }
            var merged: (endIndex: Int, compound: KanjiCompound)?
            let upper = min(i + compoundMergeMaxRunLength, tokens.count)
            for j in stride(from: upper - 1, through: i + 1, by: -1) {
                let run = Array(tokens[i...j])
                guard isContiguousKanjiCompoundRun(run) else { continue }
                let surface = run.map { leadingKanjiBlock(in: $0.base) }.joined()
                guard surface.count >= 2 else { continue }
                if startsWithNumeral(surface), !numeralJukujikunCompounds.contains(surface) {
                    // 何色 is a lexical homograph, not a numeral+counter (三人). Let
                    // interrogative 何+kanji headwords merge so the sentence picker can run.
                    guard surface.first == "何", isKanjiOnlySurface(surface) else { continue }
                }
                let mecabReading = run.map(\.reading).joined()
                let kanjiEnd = kanjiBlockEnd(in: run[run.count - 1], text: text)
                guard kanjiEnd > run[0].range.lowerBound else { continue }
                let range = run[0].range.lowerBound..<kanjiEnd
                guard let reading = okuriganaHeadwordKanjiReading(
                    kanjiSurface: surface,
                    lastTokenBase: run[run.count - 1].base,
                    mecabReading: mecabReading,
                    in: text,
                    at: range
                ) ?? JMDictStore.shared.compoundMergedReading(
                    forSurface: surface,
                    mecabReading: mecabReading,
                    in: text,
                    at: range
                ) else { continue }
                merged = (j, KanjiCompound(range: range, reading: reading))
                break
            }
            if let merged {
                out.append(merged.compound)
                i = merged.endIndex + 1
            } else {
                i += 1
            }
        }
        return out
    }

    /// The kanji run may belong to a longer headword that keeps the last token's okurigana:
    /// 大 + 食い is 大食い (おおぐい), not 大食 (たいしょく); 上 + 手い is 上手い (うまい).
    /// Tries the kana after the kanji, longest first, and returns the headword's reading
    /// minus that kana, so the ruby covers only the kanji (大食 → おおぐ).
    private static func okuriganaHeadwordKanjiReading(
        kanjiSurface: String,
        lastTokenBase: String,
        mecabReading: String,
        in sentence: String,
        at range: Range<String.Index>
    ) -> String? {
        let tail = lastTokenBase.drop { isKanjiOnlySurface(String($0)) }
        guard !tail.isEmpty, tail.allSatisfy({ isKanaSurface(String($0)) }) else { return nil }
        for length in stride(from: tail.count, through: 1, by: -1) {
            let okurigana = String(tail.prefix(length))
            guard let reading = JMDictStore.shared.compoundMergedReading(
                forSurface: kanjiSurface + okurigana,
                mecabReading: mecabReading,
                in: sentence,
                at: range
            ), reading.hasSuffix(okurigana), reading.count > okurigana.count else { continue }
            return String(reading.dropLast(okurigana.count))
        }
        return nil
    }

    /// Kanji at the start of a MeCab token (e.g. 食 in 食っ).
    private static func leadingKanjiBlock(in base: String) -> String {
        var out = ""
        for ch in base {
            guard isKanjiOnlySurface(String(ch)) else { break }
            out.append(ch)
        }
        return out
    }

    private static func kanjiBlockEnd(in token: Annotation, text: String) -> String.Index {
        var index = token.range.lowerBound
        while index < token.range.upperBound {
            let ch = String(text[index])
            guard isKanjiOnlySurface(ch) else { break }
            index = text.index(after: index)
        }
        return index
    }

    /// Only the last token may carry okurigana. A kana tail mid-run (上げ+方) would join
    /// the kanji around it into an unrelated headword (上方/じょうほう) whose ruby then
    /// spans the kana too.
    private static func isContiguousKanjiCompoundRun(_ run: [Annotation]) -> Bool {
        guard run.count >= 2 else { return false }
        guard run.allSatisfy({ !leadingKanjiBlock(in: $0.base).isEmpty }) else { return false }
        guard run.dropLast().allSatisfy({ isKanjiOnlySurface($0.base) }) else { return false }
        for k in 1..<run.count where run[k - 1].range.upperBound != run[k].range.lowerBound {
            return false
        }
        return true
    }

    private static func isKanjiOnlySurface(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return s.unicodeScalars.allSatisfy { u in
            (0x3400...0x4DBF).contains(u.value) || (0x4E00...0x9FFF).contains(u.value) || u.value == 0x3005
        }
    }

    /// MeCab often emits one ruby over a kanji–kana–kanji stretch:
    /// 疲れ様 → "つか　さま" (center kana replaced with U+3000) or 間に合 → "まにあ"
    /// (center kana kept in the reading). Either way Core Text piles the whole
    /// reading onto the first glyphs. Split onto each kanji run instead.
    private enum RubySurfaceRun {
        case kanji(Range<String.Index>)
        case kana(String)
    }

    private static func splitMixedKanjiKanaRuby(
        _ annotation: FuriganaAnnotation,
        in text: String
    ) -> [FuriganaAnnotation] {
        let runs = rubySurfaceRuns(in: annotation.range, text: text)
        guard !runs.isEmpty else { return [annotation] }
        let kanjiCharRanges = individualKanjiRanges(in: annotation.range, text: text)
        let kanjiRuns = runs.compactMap { run -> Range<String.Index>? in
            if case .kanji(let range) = run { return range }
            return nil
        }
        let hasKana = runs.contains { if case .kana = $0 { return true } else { return false } }

        if let parts = RubyReadingSplit.ideographicSpaceParts(for: annotation.reading),
           parts.count == kanjiCharRanges.count {
            return zip(parts, kanjiCharRanges).map { FuriganaAnnotation(reading: $0, range: $1) }
        }

        if !hasKana, kanjiCharRanges.count >= 2 {
            if let parts = RubyReadingSplit.confidentKanjiReadingPieces(
                fullKanjiReading: annotation.reading,
                kanjiCount: kanjiCharRanges.count
            ), parts.count == kanjiCharRanges.count {
                return zip(parts, kanjiCharRanges).map { FuriganaAnnotation(reading: $0, range: $1) }
            }
            return [annotation]
        }

        guard hasKana, kanjiRuns.count >= 1, runs.count >= 2 else { return [annotation] }
        return alignReadingToKanjiRuns(runs: runs, reading: annotation.reading) ?? [annotation]
    }

    private static func individualKanjiRanges(
        in range: Range<String.Index>,
        text: String
    ) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var index = range.lowerBound
        while index < range.upperBound {
            let ch = String(text[index])
            guard isKanjiOnlySurface(ch) else { break }
            let next = text.index(after: index)
            out.append(index..<next)
            index = next
        }
        return out
    }

    private static func rubySurfaceRuns(
        in range: Range<String.Index>,
        text: String
    ) -> [RubySurfaceRun] {
        var runs: [RubySurfaceRun] = []
        var index = range.lowerBound
        while index < range.upperBound {
            if isKanjiOnlySurface(String(text[index])) {
                let start = index
                index = text.index(after: index)
                runs.append(.kanji(start..<index))
            } else if isKanaSurface(String(text[index])) {
                let start = index
                index = text.index(after: index)
                while index < range.upperBound, isKanaSurface(String(text[index])) {
                    index = text.index(after: index)
                }
                runs.append(.kana(String(text[start..<index])))
            } else {
                return []
            }
        }
        return runs
    }

    private static func alignReadingToKanjiRuns(
        runs: [RubySurfaceRun],
        reading: String
    ) -> [FuriganaAnnotation]? {
        var remaining = Substring(reading)
        var pendingKanji: [Range<String.Index>] = []
        var result: [FuriganaAnnotation] = []

        func flushPending(with piece: String) -> Bool {
            guard !piece.isEmpty, !pendingKanji.isEmpty else { return false }
            if pendingKanji.count == 1 {
                result.append(FuriganaAnnotation(reading: piece, range: pendingKanji[0]))
            } else if piece.count == pendingKanji.count {
                // Only one nonempty partition is possible in this case. Avoid
                // enumerating all partitions of a long clip token otherwise.
                for (part, range) in zip(piece, pendingKanji) {
                    result.append(FuriganaAnnotation(reading: String(part), range: range))
                }
            } else {
                let merged = pendingKanji.first!.lowerBound..<pendingKanji.last!.upperBound
                result.append(FuriganaAnnotation(reading: piece, range: merged))
            }
            pendingKanji.removeAll()
            return true
        }

        for (index, run) in runs.enumerated() {
            switch run {
            case .kanji(let range):
                pendingKanji.append(range)
            case .kana(let kana):
                // Match the written suffix even when it occurs earlier.
                let options: String.CompareOptions = index == runs.count - 1 ? [.backwards, .anchored] : []
                guard let match = remaining.range(of: kana, options: options) else { return nil }
                if !pendingKanji.isEmpty {
                    let piece = String(remaining[..<match.lowerBound])
                    guard flushPending(with: piece) else { return nil }
                } else if match.lowerBound != remaining.startIndex {
                    return nil
                }
                remaining = remaining[match.upperBound...]
            }
        }
        if !pendingKanji.isEmpty {
            let piece = String(remaining)
            guard flushPending(with: piece) else { return nil }
            remaining = Substring()
        }
        guard remaining.isEmpty, !result.isEmpty else { return nil }
        return result
    }

    private static func isKanaSurface(_ s: String) -> Bool {
        guard !s.isEmpty else { return false }
        return s.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return (0x3040...0x309F).contains(value)
                || (0x30A0...0x30FF).contains(value)
                || (0xFF66...0xFF9D).contains(value)
                || value == 0x30FC
        }
    }

    // MARK: - Numeral + counter sound changes

    /// Numerals that shorten (いち → いっ) before a counter, and the counter rows that
    /// trigger it: k/s/t/h for 一 八 十, k/h only for 六 百 (六歳 stays ろくさい).
    private static let numeralSokuon: [Character: (plain: String, short: String, rows: String)] = [
        "一": ("いち", "いっ", "kst h"),
        "八": ("はち", "はっ", "kst h"),
        "十": ("じゅう", "じゅっ", "kst h"),
        "六": ("ろく", "ろっ", "k h"),
        "百": ("ひゃく", "ひゃっ", "k h"),
    ]

    /// After 三 / 何 the counter voices, but not the same way for every counter
    /// (三本 さんぼん, 三分 さんぷん, 三階 さんがい), so only these are changed.
    private static let sanNanCounterReadings: [Character: (plain: String, changed: String)] = [
        "本": ("ほん", "ぼん"), "匹": ("ひき", "びき"), "杯": ("はい", "ばい"),
        "百": ("ひゃく", "びゃく"), "千": ("せん", "ぜん"), "階": ("かい", "がい"),
        "軒": ("けん", "げん"), "足": ("そく", "ぞく"), "分": ("ふん", "ぷん"),
        "泊": ("はく", "ぱく"), "歩": ("ほ", "ぽ"),
    ]

    private static let handakuten: [Character: Character] = ["は": "ぱ", "ひ": "ぴ", "ふ": "ぷ", "へ": "ぺ", "ほ": "ぽ"]

    private static func kanaRow(_ kana: Character) -> Character? {
        if "かきくけこ".contains(kana) { return "k" }
        if "さしすせそ".contains(kana) { return "s" }
        if "たちつてと".contains(kana) { return "t" }
        if "はひふへほ".contains(kana) { return "h" }
        return nil
    }

    /// MeCab reads a numeral and its counter as separate words (一/いち + 頭/とう), so the
    /// ruby says いちとう where the word is いっとう. Fix the sound change when the two
    /// rubies sit side by side: 一頭 いっとう, 八本 はっぽん, 六個 ろっこ, 三本 さんぼん.
    /// Words MeCab already reads whole (十分, 一生) are one ruby and are left alone.
    private static func applyNumeralCounterSoundChanges(
        _ annotations: [FuriganaAnnotation],
        in text: String
    ) -> [FuriganaAnnotation] {
        var out = annotations.sorted { $0.range.lowerBound < $1.range.lowerBound }
        guard out.count > 1 else { return out }
        for i in 0..<(out.count - 1) {
            let numeral = out[i]
            let counter = out[i + 1]
            let numeralSurface = text[numeral.range]
            guard numeralSurface.count == 1, let n = numeralSurface.first,
                  numeral.range.upperBound == counter.range.lowerBound,
                  let c = text[counter.range].first,
                  let counterKana = counter.reading.first
            else { continue }
            // 十三 / 八十 are one number, not a numeral and its counter.
            if "〇一二三四五六七八九十".contains(c) { continue }

            if let rule = numeralSokuon[n], numeral.reading == rule.plain,
               let row = kanaRow(counterKana), rule.rows.contains(row) {
                out[i] = FuriganaAnnotation(reading: rule.short, range: numeral.range)
                if row == "h", let p = handakuten[counterKana] {
                    out[i + 1] = FuriganaAnnotation(
                        reading: String(p) + counter.reading.dropFirst(),
                        range: counter.range
                    )
                }
            } else if (n == "三" && numeral.reading == "さん") || (n == "何" && numeral.reading == "なん"),
                      text[counter.range].count == 1,
                      let change = sanNanCounterReadings[c], counter.reading == change.plain {
                out[i + 1] = FuriganaAnnotation(reading: change.changed, range: counter.range)
            }
        }
        return out
    }

    /// Replaces the ruby on number + counter spans (七日 なのか, 7日 なのか, 三本 さんぼん)
    /// with readings from `JapaneseCounterReading`. A span is skipped when another ruby
    /// straddles its edge, so a merged compound is never cut in half.
    private static func overlayCounterReadings(
        _ annotations: [FuriganaAnnotation],
        tokens: [Annotation],
        text: String
    ) -> [FuriganaAnnotation] {
        let spans = JapaneseCounterReading.spans(in: tokens, text: text).filter { span in
            !annotations.contains { a in
                a.range.overlaps(span.range)
                    && (a.range.lowerBound < span.range.lowerBound || a.range.upperBound > span.range.upperBound)
            }
        }
        guard !spans.isEmpty else { return annotations }
        var out = annotations.filter { a in !spans.contains { $0.range.overlaps(a.range) } }
        for span in spans {
            out += span.isWholeToken
                ? span.annotations.flatMap { splitMixedKanjiKanaRuby($0, in: text) }
                : span.annotations
        }
        return out.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func startsWithNumeral(_ s: String) -> Bool {
        guard let first = s.first else { return false }
        return "〇零一二三四五六七八九十百千万億何幾".contains(first)
    }
}
