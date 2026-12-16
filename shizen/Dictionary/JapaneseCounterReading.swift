//
//  JapaneseCounterReading.swift
//  shizen
//
//  Ruby for a number followed by a counter (七日 なのか, 三本 さんぼん, 7日 なのか).
//

import Foundation
import Mecab_Swift
import StringTools

/// MeCab reads a number and its counter as separate words (七/なな + 日/にち), and has no
/// reading at all for Arabic digits, so its ruby misses the sound changes (いっぽん),
/// the native readings (ふつか, ひとり, はたち) and the counter-specific digit readings
/// (よじ, くがつ). This rebuilds the ruby for those spans from a counter table.
///
/// Only spans MeCab splits into numeral tokens + a counter token are rebuilt. Lexicalized
/// words MeCab keeps whole (一緒, 一番, 三日月, 十分 "enough") keep MeCab's reading.
nonisolated enum JapaneseCounterReading {
    /// A stretch of text whose MeCab ruby should be replaced by `annotations`.
    struct Span {
        let range: Range<String.Index>
        let annotations: [FuriganaAnnotation]
        /// One MeCab-read token (一月, 一つ): the caller still splits kanji/kana ruby.
        let isWholeToken: Bool
    }

    static func spans(in tokens: [Annotation], text: String) -> [Span] {
        var out: [Span] = []
        var i = 0
        while i < tokens.count {
            if let (span, next) = numeralCounterSpan(startingAt: i, in: tokens, text: text) {
                out.append(span)
                i = next
                continue
            }
            if let span = monthTokenSpan(at: i, in: tokens) { out.append(span) }
            // A numeral run that is not a count (二三日 "two or three days") is skipped
            // whole, so its tail (三日) is not read as one.
            i += 1
            while i < tokens.count, tokens[i].range.lowerBound == tokens[i - 1].range.upperBound,
                  tokens[i - 1].base.allSatisfy(isNumeralChar),
                  tokens[i].base.allSatisfy(isNumeralChar) {
                i += 1
            }
        }
        return out
    }

    // MARK: - Matching

    private static func numeralCounterSpan(
        startingAt start: Int,
        in tokens: [Annotation],
        text: String
    ) -> (Span, Int)? {
        let first = tokens[start]
        guard let firstChar = first.base.first, isNumeralChar(firstChar) else { return nil }
        // 1.5時間: a decimal, not a count. A run is only matched from its start.
        if first.range.lowerBound > text.startIndex {
            let before = text[text.index(before: first.range.lowerBound)]
            if before == "." || before == "．" || isNumeralChar(before) { return nil }
        }

        var end = start
        var numeral = first.base
        var rangeEnd = first.range.upperBound
        while end + 1 < tokens.count, tokens[end + 1].range.lowerBound == rangeEnd {
            let next = tokens[end + 1].base
            if next.allSatisfy(isNumeralChar) {
                numeral += next
            } else if next == ",", end + 2 < tokens.count,
                      tokens[end + 2].base.count == 3, tokens[end + 2].base.allSatisfy(isDigit),
                      numeral.allSatisfy(isDigit) {
                // 1,000円: MeCab splits on the comma.
                numeral += ","
            } else {
                break
            }
            end += 1
            rangeEnd = tokens[end].range.upperBound
        }
        guard numeral.allSatisfy(isNumeralChar) || numeral.allSatisfy({ isDigit($0) || $0 == "," }),
              end + 1 < tokens.count
        else { return nil }

        let counterToken = tokens[end + 1]
        guard counterToken.range.lowerBound == rangeEnd,
              let (counter, suffix) = counterMatch(counterToken.base),
              let number = ParsedNumber(numeral)
        else { return nil }

        let afterMonth: Bool = {
            guard start > 0, tokens[start - 1].range.upperBound == first.range.lowerBound else { return false }
            return tokens[start - 1].base.hasSuffix("月")
        }()

        let numeralRange = first.range.lowerBound..<rangeEnd
        guard var annotations = buildAnnotations(
            number: number,
            counter: counter,
            isDate: afterMonth,
            numeralRange: numeralRange,
            counterStart: counterToken.range.lowerBound,
            text: text
        ) else { return nil }

        if let suffix {
            let suffixStart = text.index(counterToken.range.lowerBound, offsetBy: counter.surface.count)
            annotations += suffix.annotations(at: suffixStart, in: text)
        }
        var spanEnd = counterToken.range.upperBound
        var next = end + 2
        // 一日中 "all day" (じゅう), 1回目 / 三人目 "the Nth" (め). Taken into the span so a
        // compound ruby over 回目 / 日中 does not block the rebuild.
        if suffix == nil, next < tokens.count, tokens[next].range.lowerBound == spanEnd,
           let reading = ["中": "じゅう", "目": "め"][tokens[next].base] {
            annotations.append(FuriganaAnnotation(reading: reading, range: tokens[next].range))
            spanEnd = tokens[next].range.upperBound
            next += 1
        }
        let span = Span(
            range: first.range.lowerBound..<spanEnd,
            annotations: annotations,
            isWholeToken: false
        )
        return (span, next)
    }

    /// MeCab reads a whole-token 一月 as いちがつ, but the JMdict pass overrides it with the
    /// higher-ranked ひとつき "one month", which breaks dates (一月一日). Keep いちがつ
    /// unless a duration word follows (一月ほど, 一月前).
    private static func monthTokenSpan(at index: Int, in tokens: [Annotation]) -> Span? {
        let token = tokens[index]
        guard token.base.count >= 2, token.base.hasSuffix("月"),
              token.base.dropLast().allSatisfy(isKanjiNumeral),
              token.reading.hasSuffix("がつ")
        else { return nil }
        if index + 1 < tokens.count, durationFollowers.contains(where: tokens[index + 1].base.hasPrefix) {
            return nil
        }
        return Span(
            range: token.range,
            annotations: [FuriganaAnnotation(reading: token.reading, range: token.range)],
            isWholeToken: true
        )
    }

    private static let durationFollowers = ["ほど", "くらい", "ぐらい", "ばかり", "前", "後", "間", "以上", "以内", "近く", "半"]

    private static func counterMatch(_ surface: String) -> (Counter, Suffix?)? {
        if let counter = counters[surface] { return (counter, nil) }
        for (suffixSurface, suffix) in suffixes where surface.hasSuffix(suffixSurface) {
            let head = String(surface.dropLast(suffixSurface.count))
            if let counter = counters[head] { return (counter, suffix) }
        }
        return nil
    }

    // MARK: - Building ruby

    private static func buildAnnotations(
        number: ParsedNumber,
        counter: Counter,
        isDate: Bool,
        numeralRange: Range<String.Index>,
        counterStart: String.Index,
        text: String
    ) -> [FuriganaAnnotation]? {
        let counterKanjiStart = text.index(counterStart, offsetBy: counter.kanaPrefix.count)
        let counterEnd = text.index(counterStart, offsetBy: counter.surface.count)
        let counterKanjiRange = counterKanjiStart..<counterEnd
        let hasCounterKanji = !counterKanjiRange.isEmpty

        // Readings for each numeral character, and the counter, before grouping.
        var pieces = number.pieces
        guard !pieces.isEmpty else { return nil }
        let key = number.finalKey
        var counterReading = counter.reading
        var wholeReading: String?
        var tailGroup: String?

        if let value = number.value, let whole = counter.whole(value, isDate) {
            wholeReading = whole
        } else if let value = number.value, value > 10, let tail = counter.tail(value % 10) {
            tailGroup = tail
        } else {
            let last = pieces.count - 1
            if case .digit(let d) = key, let override = counter.digit[d] {
                pieces[last] = override
            }
            if counter.sokuon.contains(key) {
                pieces[last] = sokuonForm(pieces[last])
            }
            if let override = counter.counterOverride[key] {
                counterReading = override
            }
        }
        // Without kanji (1つ) there is nothing to hang ruby on but the digits, and
        // some views reserve ruby space only for lines with kanji.
        guard hasCounterKanji || number.isKanji else { return nil }

        if let wholeReading {
            let end = hasCounterKanji ? counterEnd : numeralRange.upperBound
            return [FuriganaAnnotation(reading: wholeReading, range: numeralRange.lowerBound..<end)]
        }

        guard number.isKanji else {
            // Arabic digits carry no per-character reading: one ruby over 7日 / 3本 / 24日.
            let reading = tailGroup.map { pieces.dropLast().joined() + $0 }
                ?? pieces.joined() + counterReading
            return [FuriganaAnnotation(reading: reading, range: numeralRange.lowerBound..<counterEnd)]
        }

        let counterKanjiReading = String(counterReading.dropFirst(counter.kanaPrefixReading.count))

        let charRanges = characterRanges(numeralRange, in: text)
        guard charRanges.count == pieces.count else { return nil }

        var out: [FuriganaAnnotation] = []
        if let tailGroup {
            // 二十四日: 二 に / 十 じゅう / 四日 よっか.
            for (piece, range) in zip(pieces.dropLast(), charRanges.dropLast()) {
                out.append(FuriganaAnnotation(reading: piece, range: range))
            }
            out.append(FuriganaAnnotation(reading: tailGroup, range: charRanges.last!.lowerBound..<counterEnd))
            return out
        }
        for (piece, range) in zip(pieces, charRanges) {
            out.append(FuriganaAnnotation(reading: piece, range: range))
        }
        if hasCounterKanji {
            out.append(FuriganaAnnotation(reading: counterKanjiReading, range: counterKanjiRange))
        }
        return out
    }

    private static func characterRanges(_ range: Range<String.Index>, in text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var i = range.lowerBound
        while i < range.upperBound {
            let next = text.index(after: i)
            out.append(i..<next)
            i = next
        }
        return out
    }

    /// いち → いっ, はち → はっ, じゅう → じゅっ, ひゃく → ひゃっ, びゃく → びゃっ.
    private static func sokuonForm(_ reading: String) -> String {
        guard let last = reading.last, "くちう".contains(last) else { return reading }
        return String(reading.dropLast()) + "っ"
    }

    // MARK: - Numbers

    enum FinalKey: Hashable {
        case digit(Int)
        case ten, hundred, thousand, man, nan
    }

    private struct ParsedNumber {
        /// nil for 何.
        let value: Int?
        let isKanji: Bool
        /// One reading per character for kanji numerals; the whole number's pieces for digits.
        let pieces: [String]
        let finalKey: FinalKey

        init?(_ raw: String) {
            if raw == "何" {
                value = nil
                isKanji = true
                pieces = ["なん"]
                finalKey = .nan
                return
            }
            if raw.allSatisfy({ isDigit($0) || $0 == "," }) {
                let ascii = String(raw.compactMap { c -> Character? in
                    if c == "," { return nil }
                    guard let v = c.wholeNumberValue else { return nil }
                    return Character(String(v))
                })
                guard ascii.count <= 12, let n = Int(ascii), n > 0 else { return nil }
                let kanji = JapaneseCounterReading.canonicalKanji(n)
                value = n
                isKanji = false
                pieces = JapaneseCounterReading.kanjiPieces(Array(kanji))
                finalKey = JapaneseCounterReading.finalKey(of: kanji)
                return
            }
            // Positional only: 二十四, 三百. Bare digit runs (二三日 "two or three days",
            // 二〇二六) are left to MeCab.
            guard raw.allSatisfy(JapaneseCounterReading.isKanjiNumeral),
                  let n = JapaneseCounterReading.kanjiValue(raw), n > 0,
                  JapaneseCounterReading.canonicalKanji(n) == raw
            else { return nil }
            value = n
            isKanji = true
            pieces = JapaneseCounterReading.kanjiPieces(Array(raw))
            finalKey = JapaneseCounterReading.finalKey(of: raw)
        }
    }

    private static let digitValues: [Character: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
    ]
    private static let digitChars: [Int: Character] = Dictionary(uniqueKeysWithValues: digitValues.map { ($1, $0) })
    private static let digitReadings: [Int: String] = [
        1: "いち", 2: "に", 3: "さん", 4: "よん", 5: "ご", 6: "ろく", 7: "なな", 8: "はち", 9: "きゅう",
    ]

    private static func isKanjiNumeral(_ c: Character) -> Bool {
        digitValues[c] != nil || "十百千万億".contains(c)
    }

    private static func isNumeralChar(_ c: Character) -> Bool {
        isKanjiNumeral(c) || isDigit(c) || c == "何"
    }

    private static func isDigit(_ c: Character) -> Bool {
        ("0"..."9").contains(c) || ("０"..."９").contains(c)
    }

    private static func kanjiValue(_ s: String) -> Int? {
        var total = 0, section = 0, digit: Int?
        for c in s {
            if let d = digitValues[c] {
                guard digit == nil else { return nil }
                digit = d
                continue
            }
            switch c {
            case "十": section += (digit ?? 1) * 10
            case "百": section += (digit ?? 1) * 100
            case "千": section += (digit ?? 1) * 1000
            case "万":
                total += (section + (digit ?? 0)) * 10_000
                section = 0
            case "億":
                total += (section + (digit ?? 0)) * 100_000_000
                section = 0
            default: return nil
            }
            digit = nil
        }
        return total + section + (digit ?? 0)
    }

    /// 2026 → 二千二十六, 10000 → 一万.
    private static func canonicalKanji(_ n: Int) -> String {
        func below10k(_ v: Int) -> String {
            var s = ""
            for (unit, char) in [(1000, "千"), (100, "百"), (10, "十")] {
                let d = (v / unit) % 10
                if d > 1 { s.append(digitChars[d]!) }
                if d > 0 { s += char }
            }
            if v % 10 > 0 { s.append(digitChars[v % 10]!) }
            return s
        }
        var s = ""
        let oku = n / 100_000_000, man = (n / 10_000) % 10_000, rest = n % 10_000
        if oku > 0 { s += below10k(oku) + "億" }
        if man > 0 { s += below10k(man) + "万" }
        s += below10k(rest)
        // 一万 / 一億 keep their 一; below10k(1) is "一".
        return s
    }

    /// Per-character readings with the 百/千 sound changes: 三百 さん+びゃく, 八千 はっ+せん.
    private static func kanjiPieces(_ chars: [Character]) -> [String] {
        chars.enumerated().map { i, c in
            let prev = i > 0 ? digitValues[chars[i - 1]] : nil
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if let d = digitValues[c] {
                if next == "百", [6, 8].contains(d) { return sokuonForm(digitReadings[d]!) }
                if next == "千", d == 8 { return "はっ" }
                return digitReadings[d]!
            }
            switch c {
            case "十": return "じゅう"
            case "百": return prev == 3 ? "びゃく" : (prev == 6 || prev == 8) ? "ぴゃく" : "ひゃく"
            case "千": return prev == 3 ? "ぜん" : "せん"
            case "万": return "まん"
            case "億": return "おく"
            default: return ""
            }
        }
    }

    private static func finalKey(of kanji: String) -> FinalKey {
        switch kanji.last {
        case "十": return .ten
        case "百": return .hundred
        case "千": return .thousand
        case "万", "億": return .man
        case let c?: return digitValues[c].map(FinalKey.digit) ?? .man
        case nil: return .man
        }
    }

    // MARK: - Counter table

    struct Counter {
        let surface: String
        /// Leading kana in the surface (か月 → "か"); ruby covers only the kanji after it.
        var kanaPrefix: String = ""
        var kanaPrefixReading: String = ""
        let reading: String
        /// Final-digit reading for this counter (4 → よ before 時/人/年/円, し before 月).
        var digit: [Int: String] = [:]
        /// Final numeral pieces that shorten (いち → いっ).
        var sokuon: Set<FinalKey> = []
        /// Counter reading after a given final numeral (三本 ぼん, 一本 ぽん).
        var counterOverride: [FinalKey: String] = [:]
        /// Whole-number native readings (一人 ひとり, 二十日 はつか). Bool = date context.
        var whole: (Int, Bool) -> String? = { _, _ in nil }
        /// Grouped final-digit + counter reading for numbers above ten (十四日 よっか).
        var tail: (Int) -> String? = { _ in nil }
    }

    private struct Suffix {
        let kanji: String
        let reading: String

        func annotations(at start: String.Index, in text: String) -> [FuriganaAnnotation] {
            let end = text.index(start, offsetBy: kanji.count)
            return [FuriganaAnnotation(reading: reading, range: start..<end)]
        }
    }

    /// MeCab tokens like 日間 / 時半 / 回目 that are a counter plus one more kanji.
    private static let suffixes: [(String, Suffix)] = [
        ("間", Suffix(kanji: "間", reading: "かん")),
        ("半", Suffix(kanji: "半", reading: "はん")),
        ("目", Suffix(kanji: "目", reading: "め")),
    ]

    private static let kRowSokuon: Set<FinalKey> = [.digit(1), .digit(6), .digit(8), .ten, .hundred]
    private static let stRowSokuon: Set<FinalKey> = [.digit(1), .digit(8), .ten]

    /// k-row counters: 一個 いっこ, 六回 ろっかい, 十階 じゅっかい.
    private static func kRow(_ surface: String, _ reading: String, voicedAfter3 voiced: String? = nil) -> Counter {
        var c = Counter(surface: surface, reading: reading, sokuon: kRowSokuon)
        if let voiced { c.counterOverride = [.digit(3): voiced, .nan: voiced] }
        return c
    }

    /// s/t-row counters: 一冊 いっさつ, 八頭 はっとう; 六 stays ろく.
    private static func stRow(_ surface: String, _ reading: String, voicedAfter3 voiced: String? = nil) -> Counter {
        var c = Counter(surface: surface, reading: reading, sokuon: stRowSokuon)
        if let voiced { c.counterOverride = [.digit(3): voiced, .nan: voiced, .thousand: voiced] }
        return c
    }

    /// h-row counters: 一本 いっぽん, 三本 さんぼん / 三分 さんぷん, 千本 せんぼん.
    private static func hRow(_ surface: String, _ reading: String, after3 voiced: String) -> Counter {
        let p = handakuten(reading)
        var override: [FinalKey: String] = [:]
        for key in kRowSokuon { override[key] = p }
        override[.digit(3)] = voiced
        override[.nan] = voiced
        override[.thousand] = voiced == p ? reading : voiced
        override[.man] = voiced == p ? reading : voiced
        return Counter(surface: surface, reading: reading, sokuon: kRowSokuon, counterOverride: override)
    }

    private static func handakuten(_ reading: String) -> String {
        let map: [Character: Character] = ["は": "ぱ", "ひ": "ぴ", "ふ": "ぷ", "へ": "ぺ", "ほ": "ぽ"]
        guard let first = reading.first, let p = map[first] else { return reading }
        return String(p) + reading.dropFirst()
    }

    private static let dayReadings: [Int: String] = [
        2: "ふつか", 3: "みっか", 4: "よっか", 5: "いつか", 6: "むいか",
        7: "なのか", 8: "ようか", 9: "ここのか", 10: "とおか", 20: "はつか",
    ]

    private static let counters: [String: Counter] = {
        var list: [Counter] = []

        // Days: native readings to 10, 14, 20, 24; 一日 is ついたち after a month.
        var day = Counter(surface: "日", reading: "にち", digit: [7: "しち", 9: "く"])
        day.whole = { n, isDate in
            if n == 1 { return isDate ? "ついたち" : nil }
            return dayReadings[n]
        }
        day.tail = { $0 == 4 ? "よっか" : nil }
        list.append(day)

        list.append(Counter(surface: "月", reading: "がつ", digit: [4: "し", 7: "しち", 9: "く"]))
        for (surface, prefix) in [("か月", "か"), ("ヶ月", "ヶ"), ("ヵ月", "ヵ"), ("カ月", "カ"), ("ケ月", "ケ")] {
            var c = kRow(surface, "かげつ")
            c.kanaPrefix = prefix
            c.kanaPrefixReading = "か"
            list.append(c)
        }
        list.append(kRow("箇月", "かげつ"))
        for (surface, prefix) in [("か所", "か"), ("ヶ所", "ヶ"), ("カ所", "カ")] {
            var c = kRow(surface, "かしょ")
            c.kanaPrefix = prefix
            c.kanaPrefixReading = "か"
            list.append(c)
        }

        var person = Counter(surface: "人", reading: "にん", digit: [4: "よ"])
        person.whole = { n, _ in n == 1 ? "ひとり" : n == 2 ? "ふたり" : nil }
        list.append(person)

        var age = stRow("歳", "さい")
        age.whole = { n, _ in n == 20 ? "はたち" : nil }
        list.append(age)
        var age2 = stRow("才", "さい")
        age2.whole = age.whole
        list.append(age2)

        list.append(Counter(surface: "時", reading: "じ", digit: [4: "よ", 7: "しち", 9: "く"]))
        list.append(Counter(surface: "年", reading: "ねん", digit: [4: "よ"]))
        list.append(Counter(surface: "円", reading: "えん", digit: [4: "よ"]))

        var minute = hRow("分", "ふん", after3: "ぷん")
        minute.counterOverride[.digit(4)] = "ぷん"
        list.append(minute)
        list.append(hRow("本", "ほん", after3: "ぼん"))
        list.append(hRow("匹", "ひき", after3: "びき"))
        list.append(hRow("杯", "はい", after3: "ばい"))
        list.append(hRow("泊", "はく", after3: "ぱく"))
        list.append(hRow("歩", "ほ", after3: "ぽ"))
        list.append(hRow("発", "はつ", after3: "ぱつ"))
        list.append(hRow("敗", "はい", after3: "ぱい"))

        list.append(kRow("個", "こ"))
        list.append(kRow("回", "かい"))
        list.append(kRow("階", "かい", voicedAfter3: "がい"))
        list.append(kRow("軒", "けん", voicedAfter3: "げん"))
        list.append(kRow("件", "けん"))
        list.append(kRow("曲", "きょく"))
        list.append(kRow("課", "か"))
        list.append(kRow("缶", "かん"))
        list.append(kRow("巻", "かん"))

        list.append(stRow("冊", "さつ"))
        list.append(stRow("足", "そく", voicedAfter3: "ぞく"))
        list.append(stRow("週", "しゅう"))
        list.append(stRow("隻", "せき"))
        list.append(stRow("頭", "とう"))
        list.append(stRow("通", "つう"))
        list.append(stRow("着", "ちゃく"))
        list.append(stRow("点", "てん"))

        for (surface, reading) in [
            ("枚", "まい"), ("度", "ど"), ("番", "ばん"), ("名", "めい"), ("秒", "びょう"),
            ("台", "だい"), ("倍", "ばい"), ("位", "い"), ("号", "ごう"), ("部", "ぶ"),
        ] {
            list.append(Counter(surface: surface, reading: reading))
        }

        list.append(Counter(surface: "年生", reading: "ねんせい", digit: [4: "よ"]))

        // 日間 / 時間 / 週間 / 回目 resolve through `suffixes` onto these entries.
        return Dictionary(list.map { ($0.surface, $0) }, uniquingKeysWith: { a, _ in a })
    }()
}
