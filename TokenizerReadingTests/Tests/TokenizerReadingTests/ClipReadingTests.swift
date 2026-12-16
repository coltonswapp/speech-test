@testable import TokenizerReading
import XCTest

final class ClipReadingTests: XCTestCase {
    func testRepeatedSurfaceUsesItsOwnReadingAndLemma() throws {
        let text = "🔑パスワードを入れないと中に入れない"
        let first = try XCTUnwrap(text.range(of: "入れない"))
        let last = try XCTUnwrap(text.range(of: "入れない", options: .backwards))
        let result = JapaneseTokenizer.clipFurigana(for: text, readings: [
            (NSRange(first, in: text), "いれない"),
            (NSRange(last, in: text), "ハイレナイ")
        ])
        XCTAssertEqual(result.annotations.filter { text[$0.range] == "入" }.map(\.reading), ["い", "はい"])
        for (range, lemma) in [(first, "入れる"), (last, "入る")] {
            let lookup = JMDictStore.shared.lookup(
                forSurface: String(text[range]), inSentence: text, tokenReading: result.kana[range]
            )
            XCTAssertEqual(lookup.resolvedLemma, lemma)
        }
    }

    func testSameTextAcrossClipsDoesNotPolluteCache() {
        let text = "入れる"
        let range = text.startIndex..<text.endIndex
        for (reading, ruby, lemma) in [("はいれる", "はい", "入る"), ("いれる", "い", "入れる")] {
            let result = JapaneseTokenizer.clipFurigana(for: text, readings: [(NSRange(range, in: text), reading)])
            XCTAssertEqual(result.annotations.map { String(text[$0.range]) }, ["入"])
            XCTAssertEqual(result.annotations.map(\.reading), [ruby])
            let lookup = JMDictStore.shared.lookup(forSurface: text, tokenReading: result.kana[range])
            XCTAssertEqual(lookup.resolvedLemma, lemma)
            XCTAssertEqual(lookup.dictionaryFormReading, lemma == "入る" ? "はいる" : nil)
        }
        XCTAssertEqual(JapaneseTokenizer.hiraganaReading(for: text), "いれる")
    }

    func testMissingOrMisalignedReadingKeepsLocalRuby() {
        let text = "入れる"
        let span = NSRange(text.startIndex..., in: text)
        for reading in [nil, "", "入れる", "haireru", "はいる", "れる", "はいれるよ"] {
            let result = JapaneseTokenizer.clipFurigana(for: text, readings: [(span, reading)])
            XCTAssertTrue(result.kana.isEmpty)
            XCTAssertEqual(result.annotations.map(\.reading), ["い"])
        }
    }

    func testCompoundCannotBePartiallyOverwritten() {
        let text = "一人"
        let result = JapaneseTokenizer.clipFurigana(for: text, readings: [(NSRange(location: 0, length: 1), "いち")])
        XCTAssertTrue(result.kana.isEmpty)
        XCTAssertEqual(result.annotations.map(\.reading), ["ひとり"])
    }

    func testOtherPotentialAndCausativeForms() {
        for (surface, reading, lemma) in [
            ("入れます", "はいれます", "入る"), ("入らせる", "はいらせる", "入る"),
            ("書ける", "かける", "書く"), ("泳げた", "およげた", "泳ぐ")
        ] {
            let lookup = JMDictStore.shared.lookup(forSurface: surface, tokenReading: reading)
            XCTAssertEqual(lookup.resolvedLemma, lemma, surface)
        }
    }

    func testSuppliedReadingCanDisambiguateOtherHomographs() {
        let text = "辛い"
        let range = text.startIndex..<text.endIndex
        for reading in ["つらい", "からい"] {
            let result = JapaneseTokenizer.clipFurigana(for: text, readings: [(NSRange(range, in: text), reading)])
            XCTAssertEqual(result.annotations.map(\.reading), [String(reading.dropLast())])
            let lookup = JMDictStore.shared.lookup(forSurface: text, tokenReading: result.kana[range])
            XCTAssertEqual(lookup.primaryEntry?.displayReading, reading)
        }
    }

    func testBreakdownUsesSentenceReadingForEachSelectedPiece() {
        let text = "またお越しください、貧乏神様。"
        let pieces = ["また", "お越しください"]
        let kana = pieces.map {
            JMDictStore.shared.kanaReadingForDisplay(surface: $0, matching: nil, inSentence: text)
        }
        XCTAssertEqual(kana.joined(), "またおこしください")
        XCTAssertEqual(JapaneseTokenizer.rubyReadings(covering: "越", in: text), ["こ"])
        XCTAssertEqual(JapaneseTokenizer.hiraganaReading(for: pieces[1], inSentence: text), "おこしください")
    }
}
