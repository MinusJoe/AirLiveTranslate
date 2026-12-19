import Foundation
import XCTest
@testable import AirPodsTranslator

final class PersonalTranslationMemoryTests: XCTestCase {
    private func entry(_ heard: String, _ corrected: String, _ translated: String) -> PersonalTranslationEntry {
        PersonalTranslationEntry(source: .english, target: .chinese, original: heard,
                                 corrected: corrected, translated: translated)
    }

    func testStrictDirectionalMatchCanRestoreEitherFormAfterRelaunch() throws {
        let saved = entry("Call Smyth at reception.", "Call Smith at reception.", "请在前台联系史密斯。")
        let memory = try PersonalTranslationMemory().saving(saved)
        let restored = try PersonalTranslationMemory.decode(memory.archive())
        let first = try XCTUnwrap(restored.match(saved.original, source: .english, target: .chinese))
        XCTAssertTrue(first.isExact)
        XCTAssertEqual(first.entry, saved)
        XCTAssertEqual(first.replacement, saved.corrected)
        XCTAssertTrue(first.label.contains("个人记忆"))
        let second = try XCTUnwrap(restored.match(saved.corrected, source: .english, target: .chinese))
        XCTAssertTrue(second.isExact)
        XCTAssertNil(second.replacement)
        XCTAssertNil(restored.match(saved.original, source: .english, target: .japanese))
        XCTAssertNil(restored.match(saved.original, source: .chinese, target: .english))
        for different in ["call Smyth at reception.", "Call  Smyth at reception.", "Call Smyth at reception?"] {
            XCTAssertNotEqual(restored.match(different, source: .english, target: .chinese)?.isExact, true)
        }
    }

    func testExplicitTerminologyOverridesBothSpellings() throws {
        let saved = entry("Call Smyth now.", "Call Smith now.", "现在联系史密斯。")
        let memory = try PersonalTranslationMemory().saving(saved)
        for term in ["Smyth", "Smith"] {
            let preferences = TranslationPreferences(terms: [
                VocabularyTerm(from: .english, to: .chinese, term: term, equivalent: "史密斯先生")
            ])
            XCTAssertNil(memory.match(saved.original, source: .english, target: .chinese, preferences: preferences))
        }
    }

    func testCourtesyVariantsAreSuggestionsAndNamesFactsOrNegationCannotBeAdopted() throws {
        let saved = entry("bring the receipt", "bring the receipt", "请带上收据。")
        let memory = try PersonalTranslationMemory().saving(saved)
        let adjacent = try XCTUnwrap(memory.match("Please bring the receipt.", source: .english, target: .chinese))
        XCTAssertFalse(adjacent.isExact)
        XCTAssertTrue(adjacent.canAdopt)
        XCTAssertNil(adjacent.replacement)
        for pair in [("Call John at reception", "Call Joan at reception"),
                     ("The price is $50", "The price is $150"),
                     ("Take gate A17 now", "Take gate B17 now"),
                     ("We can book now", "We can't book now"),
                     ("I will pay .5 USD", "I will pay 5 USD"),
                     ("Do not cancel", "Do cancel")] {
            let source = entry(pair.0, pair.0, "译文")
            let store = try PersonalTranslationMemory().saving(source)
            let match = store.match(pair.1, source: .english, target: .chinese)
            XCTAssertNotEqual(match?.isExact, true)
            XCTAssertNotEqual(match?.canAdopt, true)
            XCTAssertNil(match?.replacement)
        }
        XCTAssertNotEqual(PersonalTranslationMemory.suggestionKey("请假三天"), "假三天")
        XCTAssertNotEqual(PersonalTranslationMemory.suggestionKey("PleaseNo"), "No")
        XCTAssertNotEqual(PersonalTranslationMemory.suggestionKey(".50"), "50")
    }

    func testProtectedCorrectionsAndUnsafeImportsRemainReferenceOnly() throws {
        let items = [
            entry("Pay 150 USD.", "Pay 50 USD.", "支付 50 美元。"),
            entry("Do not book.", "Do book.", "请预订。"),
            entry("Pay 50 USD.", "Pay 50 USD.", "支付 500 美元。"),
            entry("Gate B12.", "Gate A12.", "登机口 A12。"),
            entry("Do not pay.", "Do not pay.", "请付款。"),
            entry("Refund $60.", "Refund $60.", "退款 €60。"),
            entry("Book a table.", "Cancel my reservation.", "取消我的预订。")
        ]
        for item in items {
            let incoming = try PersonalTranslationMemory().saving(item)
            let store = try PersonalTranslationMemory().merging(PersonalTranslationMemory.decode(incoming.archive()))
            let match = try XCTUnwrap(store.match(item.original, source: item.source, target: item.target))
            XCTAssertFalse(match.isExact, item.original)
            XCTAssertFalse(match.canAdopt, item.original)
            XCTAssertNil(match.replacement)
        }
    }

    func testImportNeverOverwritesOrCreatesConflictingAliases() throws {
        let first = entry("Call Smyth.", "Call Smith.", "请联系史密斯。")
        let second = entry("Call Smith.", "Call Smith.", "另一译法")
        let independent = entry("Hello.", "Hello.", "你好。")
        let local = try PersonalTranslationMemory().saving(first)
        XCTAssertThrowsError(try local.saving(second))
        let incoming = try PersonalTranslationMemory().saving(second).saving(independent)
        let merged = try local.merging(incoming)
        XCTAssertEqual(merged.entries, [first, independent])
        XCTAssertEqual(try merged.merging(incoming).entries, merged.entries)
        XCTAssertEqual(try merged.removing(first.id).entries, [independent])
        XCTAssertThrowsError(try local.saving(entry("", "", "")))
        XCTAssertThrowsError(try local.saving(entry("Empty.", "Empty.", "⟦ALT0⟧")))
        let bytes = try local.archive()
        let text = String(decoding: bytes, as: UTF8.self)
        XCTAssertFalse(text.contains("credentialSlot"))
        XCTAssertFalse(text.contains("baseURL"))
        XCTAssertThrowsError(try PersonalTranslationMemory.decode(Data(bytes.dropLast())))
        XCTAssertThrowsError(try PersonalTranslationMemory.decode(Data(text.replacingOccurrences(of: "zh-Hans", with: "invalid").utf8)))
        XCTAssertThrowsError(try PersonalTranslationMemory.decode(Data(repeating: 0, count: PersonalTranslationMemory.byteLimit + 1)))
    }
}
