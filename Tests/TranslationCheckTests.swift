import Foundation
import XCTest
@testable import AirPodsTranslator

final class TranslationCheckTests: XCTestCase {
    private func inspect(_ a: String, _ b: String) throws -> TranslationCheck {
        try XCTUnwrap(TranslationCheck(original: a, translated: b, source: .english, target: .chinese))
    }

    func testDepositAndExcludedAmountCanMoveButCannotSwapMeaning() throws {
        let phrase = "The deposit is $150, not $50."
        let same = try inspect(phrase, "押金不是50美元，而是150美元。")
        XCTAssertEqual(same.original.map(\.raw), ["$150", "not", "$50"])
        XCTAssertTrue(same.concerns.isEmpty)
        let changed = try inspect(phrase, "押金是50美元，不是150美元。")
        XCTAssertTrue(changed.concerns.contains(.negative))
        XCTAssertTrue(try inspect(phrase, "押金是150美元。").concerns.contains(.money))
    }

    func testMoneyNormalizationAndUncertainCurrencyHasLimitedScope() throws {
        XCTAssertTrue(try inspect("USD 1,250.00", "１，２５０美元").concerns.isEmpty)
        XCTAssertTrue(try inspect("$150", "一百五十美元").concerns.isEmpty)
        XCTAssertTrue(try inspect("One hundred and fifty dollars", "押金150美元").concerns.isEmpty)
        XCTAssertTrue(try inspect("Fifteen dollars", "50美元").concerns.contains(.money))
        XCTAssertTrue(try inspect("USD 80 and ¥40", "80欧元和40元").concerns.contains(.money))
        XCTAssertTrue(try inspect("¥500", "500日元").concerns.isEmpty)
        XCTAssertTrue(try inspect("EUR 150", "150美元").concerns.contains(.money))
    }

    func testClockIncludesThePeriodAndDoesNotNeedASpaceBeforeChinese() throws {
        XCTAssertTrue(try inspect("Check in at 3:30 PM.", "下午3:30入住。").concerns.isEmpty)
        XCTAssertTrue(try inspect("3:30 AM", "下午3:30入住").concerns.contains(.timing))
        XCTAssertTrue(try inspect("Check in at 3 PM", "下午三点入住").concerns.isEmpty)
        XCTAssertTrue(try inspect("12:00 AM", "凌晨12点").concerns.isEmpty)
        XCTAssertTrue(try inspect("Tomorrow at 16:00", "明天16:00").concerns.isEmpty)
        XCTAssertTrue(try inspect("Friday", "周六").concerns.contains(.timing))
    }

    func testNumberLabelIsNotANegativeAnswer() throws {
        XCTAssertTrue(try inspect("Room No. 203", "203号房").concerns.isEmpty)
        XCTAssertTrue(try inspect("No.", "是。").concerns.contains(.negative))
        XCTAssertTrue(try inspect("Gate B7", "登机口B8").concerns.contains(.numbers))
        XCTAssertTrue(try inspect("Flight AA321", "航班AA321").concerns.isEmpty)
        XCTAssertTrue(try inspect("12%", "优惠20%").concerns.contains(.numbers))
    }

    func testDoesNotAssertPolarityOutsideSupportedLanguages() throws {
        let review = try XCTUnwrap(TranslationCheck(original: "No", translated: "Non",
                                                     source: .english, target: AppLanguage(rawValue: "fr")))
        XCTAssertTrue(review.concerns.isEmpty)
        XCTAssertNil(TranslationCheck(original: "Hello", translated: "您好", source: .english, target: .chinese))
        XCTAssertNil(TranslationCheck(original: "Room 100", translated: "", source: .english, target: .chinese))
        XCTAssertNil(TranslationCheck(original: "203", translated: "203", source: .english, target: .chinese))
    }
}
