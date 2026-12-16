@testable import TokenizerReading
import XCTest

/// 取り is と after a particle (verb 取る) but ど in rendaku compounds like 段取り.
final class TorikaReadingTests: XCTestCase {
    func testToruAfterWoIsTo() {
        XCTAssertEqual(JapaneseTokenizer.rubyReadings(covering: "取", in: "まずはダイヤモンドを取ります。"), ["と"])
    }

    func testToruAfterMoIsTo() {
        XCTAssertEqual(JapaneseTokenizer.rubyReadings(covering: "取", in: "あとは盾と弓も取ります。"), ["と"])
    }

    func testDandoriKeepsRendaku() {
        XCTAssertEqual(JapaneseTokenizer.rubyReadings(covering: "段取", in: "段取り").joined(), "だんど")
    }

    func testHajimemashiteUnchanged() {
        XCTAssertEqual(JapaneseTokenizer.rubyReadings(covering: "初", in: "初めまして"), ["はじ"])
    }
}
