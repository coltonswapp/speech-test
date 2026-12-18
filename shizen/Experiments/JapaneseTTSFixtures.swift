#if DEBUG
import Foundation

/// Sequence identifies the dictionary entry; reading disambiguates entries with the same spelling.
struct JapaneseTTSFixture: Identifiable, Equatable {
    let sequence: Int
    let expression: String
    let reading: String
    let meaning: String
    let pitch: String?

    var id: String { "\(sequence)-\(expression)-\(reading)" }

    init(_ sequence: Int, _ expression: String, _ reading: String, _ meaning: String, pitch: String? = nil) {
        self.sequence = sequence
        self.expression = expression
        self.reading = reading
        self.meaning = meaning
        self.pitch = pitch
    }

    // Pitch annotations use Tokyo Yomigana notation. The はし contrasts are documented at
    // https://docs.cloud.google.com/text-to-speech/docs/phonemes; 雨 / 飴 are documented at
    // https://www.tofugu.com/japanese/japanese-pronunciation/. Other accents need review.
    static let all: [Self] = [
        .init(1198430, "会計", "かいけい", "Bill / checkout"),
        .init(1378450, "生", "なま", "Raw"),
        .init(2088240, "生", "せい", "Life / birth"),
        .init(1171900, "雨", "あめ", "Rain", pitch: "^あ!め"),
        .init(1153520, "飴", "あめ", "Candy", pitch: "^あめ"),
        .init(1581610, "端", "はし", "Edge", pitch: "^はし"),
        .init(1476410, "箸", "はし", "Chopsticks", pitch: "^は!し"),
        .init(1237410, "橋", "はし", "Bridge", pitch: "^はし!"),
        .init(1579110, "今日", "きょう", "Today"),
        .init(1584660, "明日", "あした", "Tomorrow"),
        .init(1353320, "上手", "じょうず", "Skilled"),
        .init(1185200, "下手", "へた", "Unskilled"),
        .init(1443530, "電車", "でんしゃ", "Train"),
        .init(1175140, "駅", "えき", "Station"),
        .init(1371260, "水", "みず", "Water"),
        .init(1206730, "学校", "がっこう", "School"),
        .init(1553170, "旅行", "りょこう", "Travel"),
        .init(1464530, "日本語", "にほんご", "Japanese language"),
        .init(1358280, "食べる", "たべる", "Eat"),
        .init(1578850, "行く", "いく", "Go"),
        .init(1259290, "見る", "みる", "See"),
        .init(1591110, "聞く", "きく", "Listen"),
        .init(1490220, "病院", "びょういん", "Hospital"),
        .init(1385170, "切符", "きっぷ", "Ticket"),
        .init(1426650, "注文", "ちゅうもん", "Order"),
        .init(1002570, "お疲れ様", "おつかれさま", "Good work"),
        .init(2133750, "よろしくお願いします", "よろしくおねがいします", "Please take care of me"),
        .init(2149640, "お待たせしました", "おまたせしました", "Sorry to keep you waiting"),
        .init(1541040, "有難うございます", "ありがとうございます", "Thank you"),
        .init(2276200, "失礼します", "しつれいします", "Excuse me"),
    ]

    static func matching(expression: String, reading: String) -> Self? {
        all.first { $0.expression == expression && $0.reading == reading }
    }
}

/// How the playground turns a word into a Chirp request. Yomigana without a `!` reads as flat
/// (heiban), so sending a bare reading as an override can erase the accent Chirp would infer.
enum JapaneseTTSPronunciationMode: String, CaseIterable, Codable {
    case pitchOnly = "Pitch marks only"
    case kanji = "Kanji text"
    case kana = "Kana text"
    case reading = "Reading override"

    var detail: String {
        switch self {
        case .pitchOnly: return "Kanji text; Yomigana override only when a pitch mark is set"
        case .kanji: return "Kanji text, no override (Chirp guesses reading and pitch)"
        case .kana: return "Kana reading as text, no override"
        case .reading: return "Bare reading as Yomigana override (old behaviour, tends to flatten)"
        }
    }
}

struct JapaneseTTSInput: Equatable {
    let expression: String
    let reading: String
    let fixture: JapaneseTTSFixture?
    /// Yomigana with accent marks typed in the playground; wins over the fixture's pitch.
    let customPitch: String?

    init(expression: String, reading: String, pitch: String? = nil) {
        self.expression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        self.reading = reading.trimmingCharacters(in: .whitespacesAndNewlines)
        self.fixture = JapaneseTTSFixture.matching(expression: self.expression, reading: self.reading)
        let trimmedPitch = pitch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.customPitch = trimmedPitch.isEmpty ? nil : trimmedPitch
    }

    init(fixture: JapaneseTTSFixture) {
        self.expression = fixture.expression
        self.reading = fixture.reading
        self.fixture = fixture
        self.customPitch = nil
    }

    var spokenText: String { reading.isEmpty ? expression : reading }
    var pitch: String? { customPitch ?? fixture?.pitch }

    /// Bare reading usable as a Yomigana override (kana only).
    var readingPronunciation: String? {
        guard !reading.isEmpty, reading != expression else { return nil }
        guard reading.unicodeScalars.allSatisfy({ (0x3041...0x30FF).contains($0.value) }) else { return nil }
        return reading
    }

    /// Splits kana into morae: small ゃゅょ etc. join the previous kana; っ, ん and ー count on their own.
    static func morae(_ kana: String) -> [String] {
        let small: Set<Character> = ["ゃ", "ゅ", "ょ", "ぁ", "ぃ", "ぅ", "ぇ", "ぉ", "ゎ", "ャ", "ュ", "ョ", "ァ", "ィ", "ゥ", "ェ", "ォ", "ヮ"]
        var result: [String] = []
        for character in kana {
            if small.contains(character), !result.isEmpty { result[result.count - 1].append(character) }
            else { result.append(String(character)) }
        }
        return result
    }

    /// Every Tokyo accent pattern for the reading: flat, then a drop after each mora.
    var accentPatterns: [(title: String, subtitle: String, yomigana: String)] {
        guard !reading.isEmpty, reading.unicodeScalars.allSatisfy({ (0x3041...0x30FF).contains($0.value) }) else { return [] }
        let morae = Self.morae(reading)
        guard !morae.isEmpty, morae.count <= 14 else { return [] }
        var patterns = [(title: "Flat · \(morae.joined())", subtitle: "Heiban [0]: rises, never drops", yomigana: "^" + morae.joined())]
        for drop in 1...morae.count {
            let head = morae[..<drop].joined()
            let tail = morae[drop...].joined()
            let kind = drop == 1 ? "Atamadaka" : drop == morae.count ? "Odaka" : "Nakadaka"
            patterns.append((title: "\(head)↘\(tail)", subtitle: "\(kind) [\(drop)]: drops after \(morae[drop - 1])", yomigana: "^\(head)!\(tail)"))
        }
        return patterns
    }
}
#endif
