@testable import TokenizerReading
import XCTest

/// Ruby for number + counter spans, written as "surface=reading" per ruby annotation.
final class CounterReadingTests: XCTestCase {
    func testDaysOfMonthUseNativeReadings() {
        assertRuby("七日", "七日=なのか")
        assertRuby("二日", "二日=ふつか")
        assertRuby("四日", "四日=よっか")
        assertRuby("八日", "八日=ようか")
        assertRuby("十日", "十日=とおか")
        assertRuby("二十日", "二十日=はつか")
        assertRuby("十四日", "十=じゅう 四日=よっか")
        assertRuby("二十四日", "二=に 十=じゅう 四日=よっか")
        assertRuby("十七日", "十=じゅう 七=しち 日=にち")
        assertRuby("十九日", "十=じゅう 九=く 日=にち")
        assertRuby("今日は七日です", "今日=きょう 七日=なのか")
    }

    func testFirstOfMonthOnlyAfterMonth() {
        assertRuby("一月一日", "一月=いちがつ 一日=ついたち")
        assertRuby("毎月一日", "毎月=まいつき 一日=ついたち")
        assertRuby("一日に三回", "一=いち 日=にち 三=さん 回=かい")
        assertRuby("一日中", "一=いち 日=にち 中=じゅう")
    }

    func testArabicDigitsGetOneRubyWithCounter() {
        assertRuby("7日に行く", "7日=なのか 行=い")
        assertRuby("1月1日", "1月=いちがつ 1日=ついたち")
        assertRuby("12月25日", "12月=じゅうにがつ 25日=にじゅうごにち")
        assertRuby("24日", "24日=にじゅうよっか")
        assertRuby("14日", "14日=じゅうよっか")
        assertRuby("20日", "20日=はつか")
        assertRuby("７日", "７日=なのか")
        assertRuby("3本", "3本=さんぼん")
        assertRuby("1分", "1分=いっぷん")
        assertRuby("1,000円", "1,000円=せんえん")
        assertRuby("3日間", "3日=みっか 間=かん")
        assertRuby("1回目", "1回=いっかい 目=め")
        // No kanji to hang ruby on.
        assertRuby("1つ", "")
    }

    func testCounterSpecificDigitReadings() {
        assertRuby("四時", "四=よ 時=じ")
        assertRuby("九時", "九=く 時=じ")
        assertRuby("七時半", "七=しち 時=じ 半=はん")
        assertRuby("4月", "4月=しがつ")
        assertRuby("四人", "四=よ 人=にん")
        assertRuby("四年生", "四=よ 年生=ねんせい")
        assertRuby("四分", "四=よん 分=ぷん")
    }

    func testSoundChanges() {
        assertRuby("一本", "一=いっ 本=ぽん")
        assertRuby("三本", "三=さん 本=ぼん")
        assertRuby("三百本", "三=さん 百=びゃっ 本=ぽん")
        assertRuby("三階", "三=さん 階=がい")
        assertRuby("一か月", "一=いっ 月=げつ")
        assertRuby("一週間", "一=いっ 週=しゅう 間=かん")
        assertRuby("八歳", "八=はっ 歳=さい")
        assertRuby("三千円", "三=さん 千=ぜん 円=えん")
    }

    func testNativeWholeReadings() {
        assertRuby("一人で", "一人=ひとり")
        assertRuby("2人", "2人=ふたり")
        assertRuby("二十歳", "二十歳=はたち")
        assertRuby("20歳", "20歳=はたち")
    }

    func testLexicalizedWordsKeepTheirReading() {
        assertRuby("十分です", "十分=じゅうぶん")
        assertRuby("一緒に", "一緒=いっしょ")
        assertRuby("一番", "一番=いちばん")
        assertRuby("三日月", "三日月=みかづき")
        assertRuby("一月前", "一月=ひとつき 前=まえ")
        // "Two or three days" is not 三日 みっか.
        assertRuby("二三日", "二=に 三=さん 日=にち")
    }

    func testHiraganaReadingUsesCounterRuby() {
        XCTAssertEqual(JapaneseTokenizer.hiraganaReading(for: "7日"), "なのか")
        XCTAssertEqual(JapaneseTokenizer.hiraganaReading(for: "一つ"), "ひとつ")
    }

    private func assertRuby(_ text: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        let actual = JapaneseTokenizer.furiganaAnnotations(for: text)
            .sorted { $0.range.lowerBound < $1.range.lowerBound }
            .map { "\(text[$0.range])=\($0.reading)" }
            .joined(separator: " ")
        XCTAssertEqual(actual, expected, text, file: file, line: line)
    }
}
