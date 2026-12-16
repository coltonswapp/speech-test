import XCTest
@testable import ExportCore

final class VocabularyExportTests: XCTestCase {
    private func card(
        _ front: String, _ meaning: String?, reading: String? = nil,
        gloss: String? = nil, context: String? = nil
    ) -> VocabularyExport.Input {
        .init(surface: front, reading: reading, primarySenseText: meaning, gloss: gloss, contextGloss: context)
    }

    func testOrderReadingAndWholePhrase() {
        let result = VocabularyExport([
            card(" 食べた ", "ate", reading: "たべた"),
            card("ありがとう", "thank you", reading: " ありがとう "),
            card("気をつけて", "take care"),
        ])
        let expected = "食べた\tたべた — ate\nありがとう\tthank you\n気をつけて\ttake care"
        XCTAssertEqual(result.ankiTSV, "#separator:tab\n#html:false\n" + expected)
        XCTAssertEqual(result.quizletTSV, expected)
        XCTAssertEqual(result.rows.first, .init(front: "食べた", back: "たべた — ate"))
        XCTAssertEqual(result.duplicateFrontCount, 0)
    }

    func testResolvedSenseAndEditsPrecedeFallbacks() {
        let result = VocabularyExport([
            card("青い", "green", gloss: "blue", context: "unripe"),
            card("雨", "my edited meaning", gloss: "rain"),
            card("山", "  ", gloss: "mountain", context: "peak"),
            card("走る", nil, reading: " ", gloss: "\t", context: "run"),
        ])
        XCTAssertEqual(result.rows.map(\.back), ["green", "my edited meaning", "mountain", "run"])
    }

    func testSeparateDelimiterAndQuotingRules() {
        let result = VocabularyExport([
            card("#deck:日本語", "a, b; <c>"),
            card(" \t声\r\n音", "say \"hi\"\nagain ", reading: "こえ\tおと"),
            card("\"花\"", "a\rb\u{2028}c"),
        ])
        XCTAssertEqual(result.ankiTSV, """
        #separator:tab
        #html:false
        "#deck:日本語"\ta, b; <c>
        声 音\t"こえ おと — say ""hi"" again"
        \"""花\"""\ta b c
        """)
        XCTAssertEqual(result.quizletTSV, """
        #deck:日本語\ta, b; <c>
        声 音\tこえ おと — say "hi" again
        "花"\ta b c
        """)
    }

    func testDuplicateFrontsAreRetainedAndSkipsCountedOnce() {
        let result = VocabularyExport([
            card("生", "raw"), card("　", nil), card("生", nil),
            card(" 生 ", "life"), card("", "empty"), card("生", "birth"),
        ])
        XCTAssertEqual(result.rows.map(\.back), ["raw", "life", "birth"])
        XCTAssertEqual(result.duplicateFrontCount, 2)
        XCTAssertEqual(result.missingFrontCount, 2)
        XCTAssertEqual(result.missingMeaningCount, 1)
    }

    func testLargeFolderPreservesEveryRow() {
        let cards = (0..<10_000).map { card("語\($0)", "word \($0)") }
        let result = VocabularyExport(cards)
        let expected = (0..<10_000).map { "語\($0)\tword \($0)" }.joined(separator: "\n")
        XCTAssertEqual(result.ankiTSV, "#separator:tab\n#html:false\n" + expected)
        XCTAssertEqual(result.quizletTSV, expected)
        XCTAssertEqual(result.duplicateFrontCount, 0)
    }

    func testEmptyAndAllSkipped() {
        for result in [VocabularyExport([]), VocabularyExport([card("猫", "  ")])] {
            XCTAssertTrue(result.rows.isEmpty)
            XCTAssertEqual(result.ankiTSV, "")
            XCTAssertEqual(result.quizletTSV, "")
        }
    }

    func testWordsUseDictionaryFormsBeforeCardFiltering() {
        var ate = card("食べた", nil)
        ate.dictionaryForm = " 食べる "
        var eat = card("食べます", "eat")
        eat.dictionaryForm = "食べる"
        var kana = card("ありがとう", nil)
        kana.dictionaryForm = "  "
        var phrase = card("気をつけて", "take care")
        phrase.isPhrase = true
        let result = VocabularyExport([ate, kana, eat, phrase,
            card("生", "life", reading: "せい"), card("生", "raw", reading: "なま"),
            card("架空語", nil)])
        XCTAssertEqual(result.words.text, "食べる\nありがとう\n生\n架空語")
        XCTAssertEqual(result.words.duplicateCount, 2)
        XCTAssertEqual(result.words.phraseCount, 1)
        XCTAssertEqual(result.rows.map(\.front), ["食べます", "気をつけて", "生", "生"])
    }

    func testWordListCannotInjectUnitsOrExtraRows() {
        let result = VocabularyExport([card(" \n##Unit", nil), card("\t", nil), card("声\r\n音\t色", nil)])
        XCTAssertEqual(result.words.text, "声 音 色")
        XCTAssertEqual(result.words.missingCount, 1)
        XCTAssertEqual(result.words.headingCount, 1)
        XCTAssertTrue(result.rows.isEmpty)
        XCTAssertEqual(VocabularyExport([card("#heading", "title")]).words.text, "")
    }
}
