// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class PizzaLanguageTests: XCTestCase {
    func testSystemUsesFirstSupportedLanguage() {
        if let expected = ProcessInfo.processInfo.environment["PIZZA_EXPECTED_LANGUAGE"] {
            XCTAssertEqual(PizzaLanguage.atLaunch, .system)
            XCTAssertEqual(PizzaLanguage.current.rawValue, expected)
        }
        XCTAssertEqual(PizzaLanguage.system.resolved(preferences: ["ko-KR", "en"]), .korean)
        XCTAssertEqual(PizzaLanguage.system.resolved(preferences: ["fr", "ko_KR"]), .korean)
        XCTAssertEqual(PizzaLanguage.system.resolved(preferences: ["en-GB", "ko"]), .english)
        XCTAssertEqual(PizzaLanguage.system.resolved(preferences: ["ja"]), .english)
        XCTAssertEqual(PizzaLanguage.system.resolved(preferences: []), .english)
    }

    func testManualSelectionTakesPriority() {
        XCTAssertEqual(PizzaLanguage.english.resolved(preferences: ["ko"]), .english)
        XCTAssertEqual(PizzaLanguage.korean.resolved(preferences: ["en-US"]), .korean)
        XCTAssertEqual(PizzaLanguage(rawValue:"ko"), .korean)
        XCTAssertEqual(PizzaLanguage(rawValue:"en"), .english)
    }

    func testValuesAreNotParsedAgain() {
        let name = "Test {0} {1} %s"
        let message: PizzaMessage = "‘\(name)’ 단축어가 필요합니다."
        XCTAssertEqual(message.rendered(in: .english), "The “Test {0} {1} %s” shortcut is required.")
        XCTAssertEqual(message.rendered(in: .korean), "‘Test {0} {1} %s’ 단축어가 필요합니다.")
    }

    func testCatalogKeepsAllArgumentsAndTranslatedLabels() throws {
        let token = try NSRegularExpression(pattern: #"\{\d+\}"#)
        func slots(_ text: String) -> [String] {
            token.matches(in:text,range:NSRange(text.startIndex...,in:text)).map {
                (text as NSString).substring(with:$0.range)
            }.sorted()
        }
        for (key, value) in PizzaLanguage.englishText {
            XCTAssertEqual(slots(key),slots(value),key)
            XCTAssertFalse(value.isEmpty,key)
            XCTAssertNil(value.range(of:"[가-힣]",options:.regularExpression),key)
            XCTAssertEqual(PizzaLanguage.korean.label(key),key)
        }
        XCTAssertEqual(PizzaLanguage.english.label(DeskFlow.idle.rawValue),"Plugged in · Battery at 0 mA")
        XCTAssertEqual(PizzaLanguage.korean.label(DeskFlow.idle.rawValue),"외부 전원 · 배터리 0 mA")
        XCTAssertEqual(DeskFlow.idle.rawValue,"외부 전원 · 배터리 0mA")
    }
}
